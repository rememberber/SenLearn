#!/usr/bin/env python3
"""Verify actual XCTest results and export small, complete successful-run evidence."""
import argparse
import hashlib
import json
import os
import re
import subprocess
from pathlib import Path

TARGETS = {"unit": "SenLearnTests", "ui": "SenLearnUITests"}
FIELDS = ("passedTests", "failedTests", "skippedTests", "expectedFailures")


def fail(message):
    raise ValueError(message)


def expected_cases(root, target):
    names = set()
    cls = re.compile(r"^\s*(?:final\s+)?class\s+(\w+)\s*:\s*XCTestCase\b")
    method = re.compile(r"^\s*func\s+(test\w+)\s*\(")
    for source in sorted((root / target).rglob("*.swift")):
        current = None
        for line in source.read_text(encoding="utf-8").splitlines():
            if match := cls.match(line):
                current = match[1]
            elif match := method.match(line):
                if current is None:
                    fail(f"Unhandled XCTest declaration: {source.name}: {match[1]}")
                identifier = f"{current}/{match[1]}()"
                if identifier in names:
                    fail(f"Repeated test declaration: {identifier}")
                names.add(identifier)
    if not names:
        fail(f"No XCTest methods in {target}")
    return names


def expected_screenshots(root):
    names = []
    for path in sorted((root / TARGETS["ui"]).rglob("*.swift")):
        names.extend(re.findall(r'\bcapture\("([^"\\]+)"\s*,', path.read_text(encoding="utf-8")))
    if not names or len(set(names)) != len(names):
        fail("Missing or duplicate explicit screenshot names")
    return set(names)


def verify_summary(summary, expected, udid, name):
    if (summary.get("result") != "Passed" or summary.get("totalTestCount") != len(expected)
            or summary.get("passedTests") != len(expected) or any(summary.get(k) != 0 for k in FIELDS[1:])):
        fail(f"Unexpected actual XCTest result: {[summary.get(k) for k in ( 'result', 'totalTestCount', *FIELDS)]}")
    configurations = summary.get("devicesAndConfigurations", [])
    if len(configurations) != 1:
        fail("Expected exactly one actual simulator configuration")
    config = configurations[0]
    device = config.get("device", {})
    if (device.get("architecture") != "arm64" or device.get("platform") != "iOS Simulator"
            or (device.get("deviceId") or "").upper() != udid.upper()
            or device.get("deviceName") != name
            or not re.fullmatch(r"\d+(?:\.\d+){1,2}", device.get("osVersion") or "")
            or not device.get("osBuildNumber")):
        fail("Actual simulator result does not match selected ARM configuration")
    if config.get("passedTests") != len(expected) or any(config.get(k) != 0 for k in FIELDS[1:]):
        fail("Actual configuration counts do not match expected test suite")
    start, finish = summary.get("startTime"), summary.get("finishTime")
    if type(start) not in (float, int) or type(finish) not in (float, int) or not 0 < start <= finish:
        fail("Missing actual test execution times")
    return device


def verify_tests(tree, target, expected):
    actual = {}
    def walk(node):
        if node.get("nodeType") == "Test Case":
            identifier = node.get("nodeIdentifier")
            url = node.get("nodeIdentifierURL", "")
            if (identifier not in expected or identifier in actual or node.get("result") != "Passed"
                    or not url.startswith(f"test://com.apple.xcode/SenLearn/{target}/")):
                fail(f"Unexpected, duplicate or non-passing XCTest case: {identifier}")
            duration = node.get("durationInSeconds")
            if type(duration) not in (float, int) or duration < 0:
                fail(f"Missing duration for actual XCTest case: {identifier}")
            actual[identifier] = {"id": identifier, "status": "Passed", "durationSeconds": duration}
        for child in node.get("children", []):
            walk(child)
    for node in tree.get("testNodes", []):
        walk(node)
    if set(actual) != expected:
        fail(f"Missing XCTest cases in {target}: {sorted(expected-set(actual))}")
    return [actual[k] for k in sorted(actual)]


def verify_screenshots(directory, expected_names, udid):
    manifest = json.loads((directory / "manifest.json").read_text(encoding="utf-8"))
    actual = {}
    for item in manifest:
        for attachment in item.get("attachments", []):
            human_name = attachment.get("suggestedHumanReadableName", "")
            matched = [n for n in expected_names if human_name.startswith(n + "_")]
            if not matched:
                continue  # Preserve other captured PNGs, but not as required evidence.
            name = max(matched, key=len)
            filename = attachment.get("exportedFileName", "")
            if (name in actual or Path(filename).name != filename or not filename.endswith(".png")
                    or not filename or (attachment.get("deviceId") or "").upper() != udid.upper()):
                fail(f"Invalid screenshot evidence: {name}")
            path = directory / filename
            if not path.is_file() or path.is_symlink():
                fail(f"Missing actual screenshot: {name}")
            data = path.read_bytes()
            if not data.startswith(b"\x89PNG\r\n\x1a\n"):
                fail(f"Invalid PNG screenshot: {name}")
            actual[name] = {"name": name, "file": filename, "size": len(data),
                            "sha256": hashlib.sha256(data).hexdigest(),
                            "test": item.get("testIdentifier")}
    if set(actual) != expected_names:
        fail(f"Missing explicit UI screenshots: {sorted(expected_names-set(actual))}")
    return [actual[k] for k in sorted(actual)]


def xcresult_json(bundle, command):
    return json.loads(subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", command, "--path", str(bundle), "--compact"]))


def collect(args):
    github_sha = os.environ["GITHUB_SHA"]
    commit = (args.metadata / "senlearn-source-commit.txt").read_text().strip()
    arch = (args.metadata / "senlearn-runner-arch.txt").read_text().strip()
    xcode = (args.metadata / "senlearn-xcode-version.txt").read_text().strip()
    if (not re.fullmatch(r"[a-f0-9]{40}", github_sha) or commit != github_sha or arch != "arm64"
            or not xcode.startswith("Xcode ") or not re.fullmatch(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", args.udid)):
        fail("Missing exact source or ARM runner/toolchain identity")
    if args.device_class not in ("iphone", "ipad") or not args.device_name.lower().startswith(args.device_class):
        fail("Wrong ordinary simulator class")
    if re.search(r"\b(mini|SE)\b", args.device_name, re.I):
        fail("Excluded small simulator configuration")
    result = {"schema": 1, "product": "SenLearn", "sourceCommit": commit,
              "runId": int(os.environ["GITHUB_RUN_ID"]), "runAttempt": int(os.environ["GITHUB_RUN_ATTEMPT"]),
              "runnerArchitecture": arch, "runnerLabel": args.runner, "xcode": xcode,
              "deviceClass": args.device_class, "acceptance": "actual iOS simulator, not physical-device benchmark",
              "suites": {}}
    candidate=json.loads((args.metadata / "senlearn-bundle.json").read_text())
    if candidate.get("sourceCommit") != commit or candidate.get("product") != "SenLearn" or candidate.get("version") != "1.0.0" or candidate.get("build") != 5:
        fail("Missing exact packaged candidate verification")
    result["candidateBundle"] = candidate
    for kind, target in TARGETS.items():
        bundle = args.metadata / f"SenLearn-{args.device_class}-{kind}.xcresult"
        if not bundle.is_dir():
            fail(f"Missing actual result bundle {bundle.name}")
        expected = expected_cases(args.root, target)
        summary = xcresult_json(bundle, "summary")
        device = verify_summary(summary, expected, args.udid, args.device_name)
        tests = verify_tests(xcresult_json(bundle, "tests"), target, expected)
        result["suites"][kind] = {"target": target, "device": device, "expectedCount": len(expected),
             "summary": {key: summary[key] for key in ("result", "totalTestCount", *FIELDS, "startTime", "finishTime")},
             "cases": tests}
    if result["suites"]["unit"]["summary"]["finishTime"] > result["suites"]["ui"]["summary"]["startTime"]:
        fail("Actual unit/UI execution order differs from CI flow")
    screenshots = args.output / "screenshots"
    screenshots.mkdir(parents=True)
    subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path",
                    str(args.metadata / f"SenLearn-{args.device_class}-ui.xcresult"), "--output-path",
                    str(screenshots), "--filter", "*.png"], check=True)
    result["screenshots"] = verify_screenshots(screenshots, expected_screenshots(args.root), args.udid)
    (args.output / "summary.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Verified {sum(s['expectedCount'] for s in result['suites'].values())} actual XCTest cases and {len(result['screenshots'])} explicit UI screenshots")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path("."))
    parser.add_argument("--metadata", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--device-class", required=True)
    parser.add_argument("--device-name", required=True)
    parser.add_argument("--udid", required=True)
    parser.add_argument("--runner", required=True)
    collect(parser.parse_args())


if __name__ == "__main__":
    main()
