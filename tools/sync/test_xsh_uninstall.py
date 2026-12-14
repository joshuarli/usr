"""The fixture-corruption helper the Python archive and release tests still import; `test_xsh_uninstall.xsh` holds the uninstall tests."""

from collections.abc import Iterator


def corruptions(value: object, where: str = "") -> Iterator[tuple[str, object]]:
    """Each copy of `value` with one leaf changed or one key dropped, named by where the change is."""
    if isinstance(value, dict):
        for key, item in value.items():
            yield f"{where}/{key} dropped", {name: entry for name, entry in value.items() if name != key}
            for inner, changed in corruptions(item, f"{where}/{key}"):
                yield inner, {**value, key: changed}
    elif isinstance(value, list):
        yield f"{where}[+]", [*value, "extra"]
        for index, item in enumerate(value):
            for inner, changed in corruptions(item, f"{where}[{index}]"):
                yield inner, [*value[:index], changed, *value[index + 1:]]
    elif isinstance(value, str):
        yield where, value + "x"
    elif isinstance(value, int):
        yield where, value + 1
