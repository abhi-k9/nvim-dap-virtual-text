"""Step over the increment and inspect the direct attribute on the next line."""

from types import SimpleNamespace


def run():
    sample = SimpleNamespace(limit=2)
    count = 1
    count += 1
    assert count == sample.limit


run()
