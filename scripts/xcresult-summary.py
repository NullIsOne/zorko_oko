#!/usr/bin/env python3
"""Сводка упавших тестов из .xcresult для лога CI.

Для каждого упавшего теста печатает причину с файлом и строкой (и аннотацию GitHub `::error`),
для крэша процесса тестов — тип исключения и верх стека упавшего потока из приложенного .ips.

Использование: xcresult-summary.py Tests.xcresult [ещё.xcresult ...]
"""

import json
import os
import re
import subprocess
import sys
import tempfile

LOCATION = re.compile(r"^(?P<file>[^:\s]+\.swift):(?P<line>\d+): (?P<message>.*)$", re.S)
CRASH_FRAMES = 12


def xcresulttool(*args):
    output = subprocess.run(["xcrun", "xcresulttool", *args], check=True, capture_output=True, text=True).stdout
    return json.loads(output) if output.strip().startswith(("{", "[")) else output


def failed_cases(node, path=()):
    """Упавшие тест-кейсы: (путь «цель › набор › тест», узел)."""
    name = node.get("name", "")
    here = path + (name,) if node.get("nodeType") in ("Unit test bundle", "Test Suite", "Test Case") else path
    if node.get("nodeType") == "Test Case" and node.get("result") == "Failed":
        yield " › ".join(here), node
    for child in node.get("children", []):
        yield from failed_cases(child, here)


def messages(node):
    """Сообщения о провалах внутри тест-кейса (с файлом и строкой, если они есть)."""
    for child in node.get("children", []):
        if child.get("nodeType") == "Failure Message":
            yield child.get("name", "")
        yield from messages(child)


def annotate(text):
    """`::error file=…,line=…::` — GitHub покажет причину прямо в PR."""
    match = LOCATION.match(text)
    message = text.replace("%", "%25").replace("\r", "").replace("\n", "%0A")
    if not match:
        print(f"::error::{message}")
        return
    path = find_source(match["file"])
    print(f"::error file={path},line={match['line']}::{message}")


def find_source(file_name):
    for root, _, files in os.walk("Packages"):
        if file_name in files:
            return os.path.join(root, file_name)
    return file_name


def print_crash(ips_path):
    with open(ips_path, encoding="utf-8") as handle:
        _, body = handle.read().split("\n", 1)
    report = json.loads(body)
    exception = report.get("exception", {})
    print(f"    крэш: {exception.get('type')} {exception.get('signal', '')} {exception.get('subtype', '')}".rstrip())
    images = report.get("usedImages", [])
    faulting = report.get("faultingThread")
    threads = report.get("threads", [])
    if faulting is None or faulting >= len(threads):
        return
    thread = threads[faulting]
    print(f"    поток {faulting} {thread.get('queue', '')}".rstrip())
    for frame in thread.get("frames", [])[:CRASH_FRAMES]:
        image = images[frame["imageIndex"]].get("name", "?") if "imageIndex" in frame else "?"
        where = f" ({frame['sourceFile']}:{frame['sourceLine']})" if "sourceFile" in frame else ""
        print(f"      {image} {frame.get('symbol', '?')}{where}")


def summarize(bundle):
    tree = xcresulttool("get", "test-results", "tests", "--path", bundle)
    cases = [case for root in tree.get("testNodes", []) for case in failed_cases(root)]
    if not cases:
        print(f"{bundle}: упавших тестов нет")
        return 0
    attachments = tempfile.mkdtemp(prefix="xcresult-attachments-")
    subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", bundle,
                    "--output-path", attachments, "--only-failures"], check=False, capture_output=True)
    crashes = {}
    manifest_path = os.path.join(attachments, "manifest.json")
    if os.path.exists(manifest_path):
        with open(manifest_path, encoding="utf-8") as handle:
            for test in json.load(handle):
                crashes[test.get("testIdentifier")] = [
                    os.path.join(attachments, item["exportedFileName"]) for item in test.get("attachments", [])
                    if item.get("exportedFileName", "").endswith(".ips")
                ]
    print(f"{bundle}: упало тестов — {len(cases)}")
    for title, case in cases:
        print(f"  ✘ {title}")
        for text in messages(case):
            print(f"    {text}")
            annotate(text if LOCATION.match(text) else f"{title}: {text}")
        for ips in crashes.get(case.get("nodeIdentifier"), []):
            print_crash(ips)
    return len(cases)


def main():
    failed = sum(summarize(bundle) for bundle in sys.argv[1:])
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
