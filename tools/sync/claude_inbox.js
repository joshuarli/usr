function prepareClaudeInbox() {
    if (Object.hasOwn(process.env, "CLAUDE_INTERCOM_INBOX")) return;
    const { execFileSync } = require("node:child_process");
    const processes = new Map();
    for (const line of execFileSync("ps", ["-axo", "pid=,ppid=,lstart=,comm="],
        { encoding: "utf8", env: { ...process.env, LC_ALL: "C" } }).split("\n")) {
        const match = line.match(/^\s*(\d+)\s+(\d+)\s+(\S+\s+\S+\s+\d+\s+\S+\s+\d+)\s+(.+?)\s*$/);
        if (match) processes.set(Number(match[1]), { parent: Number(match[2]), start: match[3], command: match[4] });
    }
    let pid = process.ppid;
    let start;
    while (pid > 1) {
        const entry = processes.get(pid);
        if (!entry) throw new Error(`cannot inspect ancestor ${pid}`);
        if (path.basename(entry.command) === "claude") { start = entry.start; break; }
        pid = entry.parent;
    }
    if (pid <= 1) throw new Error("cannot find an ancestor Claude process");
    const state = process.env.XDG_STATE_HOME || path.join(process.env.HOME, ".local", "state");
    if (!path.isAbsolute(state)) throw new Error("XDG_STATE_HOME must be absolute");
    const directory = path.join(state, "agent-intercom", "claude-inbox");
    fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
    const dirStat = fs.lstatSync(directory);
    if (!dirStat.isDirectory() || dirStat.uid !== process.getuid() || (dirStat.mode & 0o777) !== 0o700)
        throw new Error(`insecure inbox directory: ${directory}`);
    const token = require("node:crypto").createHash("sha256").update(start).digest("hex").slice(0, 16);
    const inbox = path.join(directory, `${pid}-${token}.jsonl`);
    const flags = fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_EXCL | fs.constants.O_NOFOLLOW;
    try {
        fs.closeSync(fs.openSync(inbox, flags, 0o600));
    } catch (error) {
        if (error.code !== "EEXIST") throw error;
    }
    const inboxStat = fs.lstatSync(inbox);
    if (!inboxStat.isFile() || inboxStat.uid !== process.getuid() || (inboxStat.mode & 0o777) !== 0o600)
        throw new Error(`insecure inbox: ${inbox}`);
    process.env.CLAUDE_INTERCOM_INBOX = inbox;
}
