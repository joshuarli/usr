import http.client
import json
import os
import re
import shutil
import ssl
import subprocess
import time
import types
import typing
import urllib.error
import urllib.request
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from typing import Literal, NotRequired, Protocol, TypedDict, cast
from urllib.parse import quote, urlsplit

API_URL = "https://api.github.com"
API_VERSION = "2022-11-28"
TIMEOUT_SECONDS = 30
ATTEMPTS = 3
MAX_RETRY_DELAY_SECONDS = 60
MAX_REST_PAGES = 100
MAX_GRAPHQL_PAGES = 20
GITHUB_ACTIONS_APP_ID = 15368
ANY_APP_ID = -1
RETRYABLE_STATUSES = frozenset((429, 500, 502, 503, 504))
GH_AUTH_REQUIRED_EXIT = 4
_LINK_NEXT = re.compile(r'<([^>]+)>\s*;\s*rel="next"')


class GitHubError(RuntimeError):
    def __init__(self, message: str, status: int | None = None) -> None:
        super().__init__(redact(message))
        self.status = status


class TransportError(GitHubError):
    def __init__(self, message: str, *, transient: bool) -> None:
        super().__init__(message)
        self.transient = transient


def redact(value: str) -> str:
    return re.sub(r"(https?://)[^/@\s]+@", r"\1[redacted]@", value)


@dataclass(frozen=True, slots=True)
class Response:
    status: int
    headers: Mapping[str, str]
    body: bytes

    @property
    def ok(self) -> bool:
        return 200 <= self.status < 300

    def json(self) -> object:
        if not self.body.strip():
            return None
        try:
            return json.loads(self.body)
        except ValueError as error:
            raise GitHubError("GitHub returned malformed JSON", self.status) from error

    def message(self) -> str:
        try:
            value = json.loads(self.body)
        except ValueError:
            return self.body.decode("utf-8", "replace").strip()[:200]
        message = value.get("message") if isinstance(value, dict) else None
        return message if isinstance(message, str) else ""


class Transport(Protocol):
    @property
    def name(self) -> str: ...

    @property
    def api_url(self) -> str: ...

    def send(self, method: str, path: str, body: bytes | None) -> Response: ...


def parse_http_response(output: bytes) -> Response:
    position = 0
    status: int | None = None
    headers: dict[str, str] = {}
    while True:
        end = output.find(b"\n", position)
        if end < 0:
            raise GitHubError("gh returned a truncated HTTP response")
        line = output[position:end].rstrip(b"\r").decode("latin-1")
        position = end + 1
        if status is None:
            parts = line.split(" ", 2)
            if len(parts) < 2 or not parts[0].startswith("HTTP/") or not parts[1].isdigit():
                raise GitHubError("gh returned an invalid HTTP status line")
            status = int(parts[1])
            continue
        if line == "":
            break
        name, separator, value = line.partition(":")
        if separator:
            key = name.strip().casefold()
            headers[key] = headers[key] + ", " + value.strip() if key in headers else value.strip()
    return Response(status, headers, output[position:])


class GhTransport:
    def __init__(self, executable: str = "gh", timeout: float = TIMEOUT_SECONDS) -> None:
        self.executable = executable
        self.timeout = timeout

    @property
    def name(self) -> str:
        return "gh"

    @property
    def api_url(self) -> str:
        return API_URL

    def send(self, method: str, path: str, body: bytes | None) -> Response:
        command = [self.executable, "api", "--include", "--method", method, path]
        if body is not None:
            command += ["--input", "-"]
        try:
            result = subprocess.run(
                command,
                input=body if body is not None else b"",
                capture_output=True,
                timeout=self.timeout,
                check=False,
            )
        except subprocess.TimeoutExpired as error:
            raise TransportError(f"gh api {path} timed out", transient=True) from error
        except OSError as error:
            raise TransportError(f"gh api {path} failed: {error}", transient=False) from error
        if result.stdout.startswith(b"HTTP/"):
            return parse_http_response(result.stdout)
        detail = result.stderr.decode("utf-8", "replace").strip() or f"gh exited {result.returncode}"
        raise TransportError(f"gh api {path}: {detail}", transient=result.returncode != GH_AUTH_REQUIRED_EXIT)


class HttpTransport:
    def __init__(self, token: str | None, api_url: str = API_URL, timeout: float = TIMEOUT_SECONDS) -> None:
        if token is not None and not _carries_credentials(api_url):
            raise GitHubError(f"refusing to send a GitHub token to {api_url}; the API URL must use https")
        self.token = token
        self._api_url = api_url.rstrip("/")
        self.timeout = timeout

    @classmethod
    def from_environment(cls) -> typing.Self:
        token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
        return cls(token or None, os.environ.get("GITHUB_API_URL") or API_URL)

    @property
    def name(self) -> str:
        return "http"

    @property
    def api_url(self) -> str:
        return self._api_url

    def send(self, method: str, path: str, body: bytes | None) -> Response:
        headers = {
            "Accept": "application/vnd.github+json",
            "User-Agent": "repomod-ghapi",
            "X-GitHub-Api-Version": API_VERSION,
        }
        if self.token is not None:
            headers["Authorization"] = "Bearer " + self.token
        if body is not None:
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(
            self._api_url + "/" + path.lstrip("/"), data=body, headers=headers, method=method
        )
        try:
            with _OPENER.open(request, timeout=self.timeout) as reply:
                return Response(reply.status, _lower_headers(reply.headers.items()), reply.read())
        except urllib.error.HTTPError as error:
            payload = error.read()
            error.close()
            return Response(error.code, _lower_headers(error.headers.items()), payload)
        except urllib.error.URLError as error:
            certificate = isinstance(error.reason, ssl.SSLCertVerificationError)
            raise TransportError(f"GitHub {method} {path}: {error}", transient=not certificate) from error
        except (TimeoutError, OSError) as error:
            raise TransportError(f"GitHub {method} {path}: {error}", transient=True) from error


def _carries_credentials(url: str) -> bool:
    parts = urlsplit(url)
    return parts.scheme == "https" or (parts.scheme == "http" and parts.hostname in ("127.0.0.1", "::1", "localhost"))


class _SameHostCredentials(urllib.request.HTTPRedirectHandler):
    def redirect_request(
        self,
        req: urllib.request.Request,
        fp: typing.IO[bytes],
        code: int,
        msg: str,
        headers: http.client.HTTPMessage,
        newurl: str,
    ) -> urllib.request.Request | None:
        redirected = super().redirect_request(req, fp, code, msg, headers, newurl)
        if redirected is not None and (
            urlsplit(newurl).netloc != urlsplit(req.full_url).netloc or not _carries_credentials(newurl)
        ):
            redirected.remove_header("Authorization")
        return redirected


_OPENER = urllib.request.build_opener(_SameHostCredentials)


def _lower_headers(items: typing.Iterable[tuple[str, str]]) -> dict[str, str]:
    headers: dict[str, str] = {}
    for name, value in items:
        key = name.casefold()
        headers[key] = headers[key] + ", " + value if key in headers else value
    return headers


def default_transport() -> Transport:
    if shutil.which("gh") is not None:
        return GhTransport()
    return HttpTransport.from_environment()


def _retry_delay(response: Response, attempt: int) -> float | None:
    secondary = response.status == 403 and (
        "retry-after" in response.headers or response.headers.get("x-ratelimit-remaining") == "0"
    )
    if response.status not in RETRYABLE_STATUSES and not secondary:
        return None
    retry_after = response.headers.get("retry-after", "")
    delay: float = float(retry_after) if retry_after.isdigit() else 0.25 * float(2**attempt)
    return delay if delay <= MAX_RETRY_DELAY_SECONDS else None


def status_error(method: str, path: str, response: Response) -> GitHubError:
    return GitHubError(f"GitHub {method} {path}: HTTP {response.status}: {response.message()}", response.status)


class GraphQLError(TypedDict):
    message: str
    path: NotRequired[list[str | int] | None]
    type: NotRequired[str | None]


class GraphQLResponse(TypedDict):
    data: NotRequired[dict[str, object] | None]
    errors: NotRequired[list[GraphQLError] | None]


@dataclass(frozen=True, slots=True)
class GraphQLResult:
    data: dict[str, object]
    errors: tuple[GraphQLError, ...]

    def errors_by_root(self, roots: set[str]) -> dict[str, str]:
        messages: dict[str, list[str]] = {root: [] for root in roots}
        for error in self.errors:
            path = error.get("path")
            root = path[0] if path is not None and len(path) > 0 else None
            affected = {root} if isinstance(root, str) and root in roots else roots
            for name in affected:
                messages[name].append(error["message"])
        return {root: "; ".join(dict.fromkeys(found)) for root, found in messages.items() if found}


class Client:
    def __init__(
        self,
        transport: Transport,
        *,
        attempts: int = ATTEMPTS,
        sleep: Callable[[float], None] = time.sleep,
    ) -> None:
        self.transport = transport
        self.attempts = attempts
        self.sleep = sleep

    def request(self, method: str, path: str, body: object = None) -> Response:
        payload = None if body is None else json.dumps(body).encode()
        for attempt in range(self.attempts):
            final = attempt == self.attempts - 1
            try:
                response = self.transport.send(method, path, payload)
            except TransportError as error:
                if final or not error.transient:
                    raise
                self.sleep(0.25 * (2**attempt))
                continue
            delay = _retry_delay(response, attempt)
            if delay is None or final:
                return response
            self.sleep(delay)
        raise GitHubError(f"GitHub {method} {path} made no attempt")

    def call(self, method: str, path: str, body: object = None) -> Response:
        response = self.request(method, path, body)
        if not response.ok:
            raise status_error(method, path, response)
        return response

    def get(self, path: str) -> object:
        return self.call("GET", path).json()

    def pages(self, path: str) -> list[Response]:
        separator = "&" if "?" in path else "?"
        current: str | None = path if "per_page=" in path else path + separator + "per_page=100"
        responses: list[Response] = []
        while current is not None:
            if len(responses) == MAX_REST_PAGES:
                raise GitHubError(f"GitHub {path}: pagination exceeded {MAX_REST_PAGES} pages")
            response = self.call("GET", current)
            responses.append(response)
            current = _next_path(response.headers.get("link", ""), self.transport.api_url)
        return responses

    def graphql(self, query: str, variables: Mapping[str, object] | None = None) -> GraphQLResult:
        response = self.call("POST", "graphql", {"query": query, "variables": dict(variables or {})})
        value = parse(response.json(), GraphQLResponse, "GraphQL response")
        data = value.get("data")
        errors = value.get("errors") or []
        if data is None:
            message = "; ".join(error["message"] for error in errors) or "GraphQL returned no data"
            raise GitHubError("GitHub GraphQL: " + message, response.status)
        return GraphQLResult(data, tuple(errors))


def _next_path(link: str, api_url: str) -> str | None:
    match = _LINK_NEXT.search(link)
    if match is None:
        return None
    target = urlsplit(match.group(1))
    base = urlsplit(api_url)
    prefix = base.path.rstrip("/") + "/"
    if (target.scheme, target.netloc) != (base.scheme, base.netloc) or not target.path.startswith(prefix):
        raise GitHubError("GitHub returned a pagination link outside the API host")
    return target.path.removeprefix(prefix) + ("?" + target.query if target.query else "")


def default_client() -> Client:
    return Client(default_transport())


T = typing.TypeVar("T")


def parse(value: object, schema: type[T], where: str) -> T:
    _check(value, schema, where)
    return cast(T, value)


def parse_list(value: object, schema: type[T], where: str) -> list[T]:
    if not isinstance(value, list):
        raise GitHubError(f"GitHub returned an invalid {where}: expected a list")
    for index, item in enumerate(cast(list[object], value)):
        _check(item, schema, f"{where}[{index}]")
    return cast(list[T], value)


_HINTS: dict[object, dict[str, object]] = {}


def _hints(schema: object) -> dict[str, object]:
    found = _HINTS.get(schema)
    if found is None:
        found = cast(dict[str, object], typing.get_type_hints(schema, include_extras=True))
        _HINTS[schema] = found
    return found


def _invalid(where: str, expected: str) -> GitHubError:
    return GitHubError(f"GitHub returned an invalid {where}: expected {expected}")


def _check(value: object, annotation: object, where: str) -> None:
    origin = typing.get_origin(annotation)
    arguments = typing.get_args(annotation)
    if origin is NotRequired or origin is typing.Required:
        _check(value, arguments[0], where)
    elif origin is types.UnionType or origin is typing.Union:
        for arm in arguments:
            try:
                _check(value, arm, where)
            except GitHubError:
                continue
            return
        raise _invalid(where, " | ".join(_describe(arm) for arm in arguments))
    elif origin is Literal:
        if not any(type(value) is type(choice) and value == choice for choice in arguments):
            raise _invalid(where, _describe(annotation))
    elif origin is list:
        if not isinstance(value, list):
            raise _invalid(where, "a list")
        for index, item in enumerate(cast(list[object], value)):
            _check(item, arguments[0], f"{where}[{index}]")
    elif origin is dict:
        if not isinstance(value, dict):
            raise _invalid(where, "an object")
        for key, item in cast(dict[object, object], value).items():
            if not isinstance(key, str):
                raise _invalid(where, "string keys")
            _check(item, arguments[1], f"{where}.{key}")
    elif typing.is_typeddict(annotation):
        if not isinstance(value, dict):
            raise _invalid(where, "an object")
        fields = cast(dict[str, object], value)
        required = cast(frozenset[str], getattr(annotation, "__required_keys__", frozenset()))
        for key, hint in _hints(annotation).items():
            if key in fields:
                _check(fields[key], hint, f"{where}.{key}")
            elif key in required:
                raise _invalid(f"{where}.{key}", "a value")
    elif annotation is None or annotation is types.NoneType:
        if value is not None:
            raise _invalid(where, "null")
    elif annotation is bool:
        if type(value) is not bool:
            raise _invalid(where, "a boolean")
    elif annotation is int:
        if type(value) is not int:
            raise _invalid(where, "an integer")
    elif annotation is float:
        if type(value) not in (int, float):
            raise _invalid(where, "a number")
    elif annotation is str:
        if not isinstance(value, str):
            raise _invalid(where, "a string")
    elif annotation is not object:
        raise GitHubError(f"schema for {where} uses unsupported type {annotation!r}")


def _describe(annotation: object) -> str:
    if annotation is None or annotation is types.NoneType:
        return "null"
    if typing.get_origin(annotation) is Literal:
        return " | ".join(repr(choice) for choice in typing.get_args(annotation))
    name = getattr(annotation, "__name__", None)
    return name if isinstance(name, str) else repr(annotation)


class RepositoryOwner(TypedDict):
    login: str


class Repository(TypedDict):
    id: int
    name: str
    full_name: str
    owner: RepositoryOwner
    private: bool
    visibility: NotRequired[str]
    default_branch: str
    archived: bool
    fork: bool
    html_url: str
    allow_auto_merge: NotRequired[bool]


class Account(TypedDict):
    login: str
    type: str


class ListedRepositoryOwner(TypedDict):
    login: NotRequired[str]


class ListedRepository(TypedDict):
    full_name: NotRequired[str]
    archived: bool
    owner: ListedRepositoryOwner


class Topics(TypedDict):
    names: list[str]


class Release(TypedDict):
    tag_name: str
    target_commitish: str
    html_url: str
    published_at: str | None
    draft: bool
    prerelease: bool


class Tag(TypedDict):
    name: str


class Commit(TypedDict):
    sha: str


class Comparison(TypedDict):
    status: Literal["identical", "ahead", "behind", "diverged"]
    ahead_by: int
    behind_by: int


class PullRequestHeadRepository(TypedDict):
    full_name: str


class PullRequestHead(TypedDict):
    ref: str
    sha: str
    repo: PullRequestHeadRepository | None


class PullRequest(TypedDict):
    number: int
    node_id: str
    html_url: str
    draft: NotRequired[bool]
    merged_at: str | None
    auto_merge: dict[str, object] | None
    head: PullRequestHead


class PullRequestMerge(TypedDict):
    merged: bool
    sha: NotRequired[str]


class PullRequestBranch(TypedDict):
    ref: str
    sha: str


class WorkflowRunPullRequest(TypedDict):
    number: int
    base: PullRequestBranch
    head: PullRequestBranch


class WorkflowRun(TypedDict):
    id: int
    name: str | None
    workflow_id: int
    path: str
    run_number: int
    run_attempt: int
    event: str
    status: str | None
    conclusion: str | None
    head_sha: str
    head_branch: str | None
    created_at: str
    updated_at: str
    run_started_at: str | None
    html_url: str
    url: str
    pull_requests: list[WorkflowRunPullRequest]


class WorkflowRuns(TypedDict):
    total_count: int
    workflow_runs: list[WorkflowRun]


class WorkflowStep(TypedDict):
    name: str
    number: int
    status: str
    conclusion: str | None
    started_at: NotRequired[str | None]
    completed_at: NotRequired[str | None]


class WorkflowJob(TypedDict):
    id: int
    run_id: int
    run_attempt: int
    run_url: str
    head_sha: str
    name: str
    status: str
    conclusion: str | None
    created_at: str
    started_at: str | None
    completed_at: str | None
    workflow_name: NotRequired[str | None]
    labels: list[str]
    runner_name: str | None
    html_url: str | None
    steps: NotRequired[list[WorkflowStep]]


class WorkflowJobs(TypedDict):
    total_count: int
    jobs: list[WorkflowJob]


class RequiredStatusCheck(TypedDict):
    context: str
    app_id: int | None


class ProtectionStatusChecks(TypedDict):
    enforcement_level: NotRequired[str]
    contexts: list[str]
    checks: list[RequiredStatusCheck]


class BranchProtection(TypedDict):
    required_status_checks: NotRequired[ProtectionStatusChecks]


class ReviewProtection(TypedDict):
    required_approving_review_count: int


class BranchProtectionSummary(TypedDict):
    enabled: bool
    required_status_checks: NotRequired[ProtectionStatusChecks]


class Branch(TypedDict):
    name: str
    protected: bool
    protection: NotRequired[BranchProtectionSummary]


class RulesetStatusCheck(TypedDict):
    context: str
    integration_id: NotRequired[int | None]


class RequiredStatusChecksParameters(TypedDict):
    required_status_checks: list[RulesetStatusCheck]
    strict_required_status_checks_policy: bool


class RequiredStatusChecksRule(TypedDict):
    type: Literal["required_status_checks"]
    parameters: RequiredStatusChecksParameters
    ruleset_id: NotRequired[int]
    ruleset_source_type: NotRequired[str]
    ruleset_source: NotRequired[str]


class BranchRule(TypedDict):
    type: str
    ruleset_id: NotRequired[int]


class PageInfo(TypedDict):
    hasNextPage: bool
    endCursor: str | None


class RollupApp(TypedDict):
    databaseId: int | None
    slug: str
    name: str


class RollupWorkflow(TypedDict):
    name: str


class RollupWorkflowRun(TypedDict):
    databaseId: int | None
    runNumber: int
    runAttempt: int | None
    workflow: RollupWorkflow


class RollupCheckSuite(TypedDict):
    databaseId: int | None
    app: RollupApp | None
    workflowRun: RollupWorkflowRun | None


RollupCheckRun = TypedDict(
    "RollupCheckRun",
    {
        "__typename": Literal["CheckRun"],
        "databaseId": int | None,
        "name": str,
        "status": str,
        "conclusion": str | None,
        "startedAt": str | None,
        "completedAt": str | None,
        "detailsUrl": str | None,
        "checkSuite": RollupCheckSuite | None,
    },
)
RollupActor = TypedDict("RollupActor", {"__typename": str, "login": str})
RollupStatusContext = TypedDict(
    "RollupStatusContext",
    {
        "__typename": Literal["StatusContext"],
        "context": str,
        "state": str,
        "targetUrl": str | None,
        "createdAt": str,
        "updatedAt": str | None,
        "creator": RollupActor | None,
    },
)
RollupContext: typing.TypeAlias = RollupCheckRun | RollupStatusContext


class RollupContexts(TypedDict):
    totalCount: int
    pageInfo: PageInfo
    nodes: list[RollupContext]


class RollupStatus(TypedDict):
    contexts: RollupContexts


class RollupCommit(TypedDict):
    statusCheckRollup: RollupStatus | None


class RollupRepository(TypedDict):
    object: RollupCommit | None


class CommitOid(TypedDict):
    oid: NotRequired[str]


class DefaultBranchRef(TypedDict):
    name: str
    target: CommitOid | None


class ParentRepository(TypedDict):
    nameWithOwner: str
    defaultBranchRef: DefaultBranchRef | None


class RepositoryMetadata(TypedDict):
    isArchived: NotRequired[bool]
    isPrivate: NotRequired[bool]
    defaultBranchRef: DefaultBranchRef | None
    parent: NotRequired[ParentRepository | None]


class RepositoryTopicName(TypedDict):
    name: str


class RepositoryTopic(TypedDict):
    topic: RepositoryTopicName


class RepositoryTopicConnection(TypedDict):
    nodes: list[RepositoryTopic]


class TopicsRepository(TypedDict):
    repositoryTopics: RepositoryTopicConnection


class OpenPullRequestNode(TypedDict):
    number: int
    url: str
    mergeable: str
    mergeStateStatus: str
    title: str
    isDraft: bool


class OpenPullRequestConnection(TypedDict):
    nodes: list[OpenPullRequestNode]


class OpenPullRequestsRepository(TypedDict):
    pullRequests: OpenPullRequestConnection


class RefName(TypedDict):
    name: str


class RefConnection(TypedDict):
    nodes: list[RefName]
    pageInfo: PageInfo


class RefsRepository(TypedDict):
    refs: RefConnection


RefTarget = TypedDict("RefTarget", {"__typename": str, "oid": str, "target": NotRequired[object]})


class TagRef(TypedDict):
    target: RefTarget | None


class TagRefRepository(TypedDict):
    ref: TagRef | None


class AutoMergePullRequest(TypedDict):
    url: str


class EnablePullRequestAutoMergePayload(TypedDict):
    pullRequest: AutoMergePullRequest


class EnablePullRequestAutoMerge(TypedDict):
    enablePullRequestAutoMerge: EnablePullRequestAutoMergePayload


ROLLUP_CONTEXT_FIELDS = (
    "totalCount pageInfo { hasNextPage endCursor } nodes { __typename "
    "... on CheckRun { databaseId name status conclusion startedAt completedAt detailsUrl "
    "checkSuite { databaseId app { databaseId slug name } "
    "workflowRun { databaseId runNumber runAttempt workflow { name } } } } "
    "... on StatusContext { context state targetUrl createdAt updatedAt creator { __typename login } } }"
)

_ROLLUP_QUERY = (
    "query($owner: String!, $name: String!, $oid: GitObjectID!, $after: String) { "
    "repository(owner: $owner, name: $name) { object(oid: $oid) { ... on Commit { "
    "statusCheckRollup { contexts(first: 100, after: $after) { " + ROLLUP_CONTEXT_FIELDS + " } } } } } }"
)


class StatusCheckRollup(TypedDict):
    total_count: int
    complete: bool
    nodes: list[RollupContext]


class RequiredCheck(TypedDict):
    context: str
    app_id: int | None
    source: Literal["ruleset", "protection"]


def repo_path(repository: str) -> str:
    owner, separator, name = repository.partition("/")
    if not separator or not owner or not name or "/" in name:
        raise GitHubError(f"repository {repository!r} is not owner/name")
    return f"repos/{quote(owner, safe='')}/{quote(name, safe='')}"


def repository(client: Client, name: str) -> Repository:
    return parse(client.get(repo_path(name)), Repository, "repository")


def workflow_run(client: Client, name: str, run_id: int) -> WorkflowRun:
    return parse(client.get(f"{repo_path(name)}/actions/runs/{run_id}"), WorkflowRun, "workflow run")


def workflow_jobs(client: Client, name: str, run_id: int) -> WorkflowJobs:
    jobs: list[WorkflowJob] = []
    totals: set[int] = set()
    for page in client.pages(f"{repo_path(name)}/actions/runs/{run_id}/jobs?filter=all"):
        value = parse(page.json(), WorkflowJobs, "workflow jobs page")
        totals.add(value["total_count"])
        jobs.extend(value["jobs"])
    if len(totals) != 1:
        raise GitHubError(f"workflow run {run_id} jobs pages disagree on total_count: {sorted(totals)}")
    total = totals.pop()
    if len(jobs) != total or len({job["id"] for job in jobs}) != len(jobs):
        raise GitHubError(f"workflow run {run_id} returned {len(jobs)} jobs for total_count {total}")
    return {"total_count": total, "jobs": jobs}


def status_check_rollup(client: Client, name: str, sha: str) -> StatusCheckRollup:
    owner, _, repository_name = name.partition("/")
    nodes: list[RollupContext] = []
    after: str | None = None
    total = 0
    for _ in range(MAX_GRAPHQL_PAGES):
        result = client.graphql(_ROLLUP_QUERY, {"owner": owner, "name": repository_name, "oid": sha, "after": after})
        if result.errors:
            raise GitHubError("GitHub GraphQL: " + "; ".join(error["message"] for error in result.errors))
        found = _path(result.data, ("repository", "object"))
        if not isinstance(found, dict):
            raise GitHubError(f"GitHub did not return commit {sha} in {name}")
        rollup = cast(dict[str, object], found).get("statusCheckRollup")
        if rollup is None:
            return {"total_count": 0, "complete": True, "nodes": []}
        page = parse(_path(rollup, ("contexts",)), RollupContexts, "status check rollup")
        total = page["totalCount"]
        nodes.extend(page["nodes"])
        if not page["pageInfo"]["hasNextPage"]:
            return {"total_count": total, "complete": len(nodes) == total, "nodes": nodes}
        after = page["pageInfo"]["endCursor"]
        if after is None or after == "":
            raise GitHubError("GitHub returned an invalid status check pagination cursor")
    return {"total_count": total, "complete": False, "nodes": nodes}


def _path(value: object, keys: tuple[str, ...]) -> object:
    for key in keys:
        if not isinstance(value, dict):
            return None
        value = cast(dict[str, object], value).get(key)
    return value


def branch(client: Client, name: str, branch_name: str) -> Branch:
    return parse(client.get(f"{repo_path(name)}/branches/{quote(branch_name, safe='')}"), Branch, "branch")


def branch_rules(client: Client, name: str, branch_name: str) -> list[BranchRule]:
    rules: list[BranchRule] = []
    for page in client.pages(f"{repo_path(name)}/rules/branches/{quote(branch_name, safe='')}"):
        rules.extend(parse_list(page.json(), BranchRule, "branch rules"))
    return rules


def required_checks(rules: list[BranchRule], protection: Branch) -> list[RequiredCheck]:
    found: list[tuple[str, int | None, Literal["ruleset", "protection"]]] = []
    for index, rule in enumerate(rules):
        if rule["type"] == "required_status_checks":
            checked = parse(rule, RequiredStatusChecksRule, f"branch rules[{index}]")
            found.extend(
                (check["context"], check.get("integration_id"), "ruleset")
                for check in checked["parameters"]["required_status_checks"]
            )
    summary = protection.get("protection")
    status_checks = summary.get("required_status_checks") if summary is not None else None
    if (
        summary is not None
        and summary["enabled"]
        and status_checks is not None
        and status_checks.get("enforcement_level") != "off"
    ):
        listed = {check["context"] for check in status_checks["checks"]}
        found.extend((check["context"], check["app_id"], "protection") for check in status_checks["checks"])
        found.extend((context, None, "protection") for context in status_checks["contexts"] if context not in listed)
    unique: dict[tuple[str, int | None], RequiredCheck] = {}
    for context, app_id, source in found:
        key = (context, None if app_id == ANY_APP_ID else app_id)
        unique.setdefault(key, {"context": key[0], "app_id": key[1], "source": source})
    return list(unique.values())
