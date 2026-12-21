#!/usr/bin/env python3
"""Тесты, которые начались, но не закончились, по логам xcodebuild (после таймаута или отмены прогона).

Понимает строки Swift Testing («Test name() started.» / «… passed after …») и XCTest
(«Test Case '-[Suite test]' started.» / «… passed (…)»). Печатает аннотации ::error для GitHub Actions.
"""
import re
import sys

SWIFT = re.compile(r"Test (?P<name>.+?) (?P<event>started|passed|failed|skipped)\b")
XCTEST = re.compile(r"Test Case '(?P<name>[^']+)' (?P<event>started|passed|failed|skipped)")


def unfinished(path):
    open_tests = {}
    with open(path, errors="replace") as log:
        for number, line in enumerate(log, 1):
            match = XCTEST.search(line) or SWIFT.search(line)
            # Случаи параметризованного теста и весь прогон закрываются строкой самого теста или итогом — их не считаем.
            if not match or match.group("name").startswith(("run", "case passing")):
                continue
            name = match.group("name").split(" with ")[0]
            if match.group("event") == "started":
                open_tests[name] = number
            else:
                open_tests.pop(name, None)
    return open_tests


def main():
    found = False
    for path in sys.argv[1:]:
        try:
            tests = unfinished(path)
        except FileNotFoundError:
            continue
        for name, number in sorted(tests.items(), key=lambda item: item[1]):
            found = True
            print(f"::error::Не закончился: {name} (начат в {path}:{number})")
    if not found:
        print("Незавершённых тестов нет")


if __name__ == "__main__":
    main()
