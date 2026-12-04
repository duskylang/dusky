import argparse
import json
import os
import re
import sys
import time
from dataclasses import dataclass
from functools import cache
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen


@dataclass(frozen=True)
class Project:
    repository: str
    tag_prefix: str
    products: tuple


PROJECTS = {
    "libuv": Project("libuv/libuv", "v", ("libuv:libuv",)),
    "mbedtls": Project("Mbed-TLS/mbedtls", "mbedtls-", ("trustedfirmware:mbed_tls", "arm:mbed_tls")),
    "tf-psa-crypto": Project("Mbed-TLS/TF-PSA-Crypto", "tf-psa-crypto-", ("trustedfirmware:tf-psa-crypto",)),
    "llhttp": Project("nodejs/llhttp", "v", ("llhttp:llhttp",)),
    "zlib_ng": Project("zlib-ng/zlib-ng", "", ("zlib-ng:zlib-ng",)),
    "sqlite": Project("sqlite/sqlite", "version-", ("sqlite:sqlite",)),
}
VERSION = r"[0-9]+(?:\.[0-9]+){2,3}"
CVE = r"CVE-[0-9]{4}-[0-9]{4,}"
MARKER = re.compile(rf"<!-- dusky-vendor ([\w-]+) ({CVE}) fixed=({VERSION}) -->")
GITHUB = "https://api.github.com/repos/"
OSV = "https://api.osv.dev/v1/query"
NVD = "https://services.nvd.nist.gov/rest/json/cves/2.0"


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)
    pins = read_pins(Path("build.zig.zon").read_text())
    pins["tf-psa-crypto"] = bundled_crypto_version(pins["mbedtls"])
    report("timezone_data is a data bundle excluded from this library audit.")
    findings = {}
    for name, version in pins.items():
        project = PROJECTS[name]
        report(f"Checking {project.repository} {version}")
        findings[name] = scan(project, version)
    repo = os.environ.get("GITHUB_REPOSITORY", "duskylang/dusky")
    issues_url = GITHUB + repo + "/issues"
    issues = github_pages(issues_url, "state=open")
    for method, url, body in issue_changes(issues_url, issues, pins, findings):
        report(f"{method} {url} — {body.get('title', body.get('state'))}")
        if not args.dry_run:
            request(url, body, method)


def read_pins(manifest):
    block = re.search(r"\.dependencies\s*=\s*\.\{(.*?)^    \},", manifest, re.M | re.S)[1]
    pins = {}
    entry = r'\s*\.(\w+)\s*=\s*\.\{([^{}]*)\},'
    while block.strip():
        match = re.match(entry, block)
        if not match:
            raise ValueError("Unrecognized dependency declaration in build.zig.zon")
        name, fields = match.groups()
        block = block[match.end():]
        if name == "timezone_data":
            continue
        if name not in PROJECTS:
            raise ValueError(f"Unclassified dependency {name}")
        fork = name.replace("_", "-")
        pin = re.search(rf'\.url\s*=\s*"https://github\.com/duskylang/{fork}/archive/refs/tags/v({VERSION})-dusk\.tar\.gz"', fields)
        if not pin:
            raise ValueError(f"Unrecognized fork or release tag for {name}")
        pins[name] = pin[1]
    return pins


def bundled_crypto_version(mbedtls):
    path = "tf-psa-crypto/include/tf-psa-crypto/build_info.h"
    url = f"https://raw.githubusercontent.com/duskylang/mbedtls/v{mbedtls}-dusk/{path}"
    header = request(url, is_text=True)
    return ".".join(re.search(rf"^#define TF_PSA_CRYPTO_VERSION_{part}\s+(\d+)$", header, re.M)[1]
                    for part in ("MAJOR", "MINOR", "PATCH"))


def scan(project, version):
    fixes, commits = advisory_evidence(project, version)
    if not fixes:
        return {}
    tags = release_versions(project)
    results = {}
    for cve, candidates in fixes.items():
        results[cve] = None
        for release in tags:
            if number(release) <= number(version):
                continue
            tag = project.tag_prefix + release
            if release in candidates or any(contains_fix(project, tag, commit) for commit in sorted(commits.get(cve, ()))):
                affected, _ = advisory_evidence(project, release)
                if cve not in affected:
                    results[cve] = release
                    break
        if results[cve] is None:
            report(f"{cve} affects {project.repository} {version}. Fixed release needs verification.")
    return results


@cache
def advisory_evidence(project, version):
    repo_url = f"https://github.com/{project.repository}.git"
    query = {"package": {"ecosystem": "GIT", "name": repo_url}, "version": project.tag_prefix + version}
    tag = project.tag_prefix + version
    release = request(f"{GITHUB}{project.repository}/git/ref/tags/{tag}")
    if release["ref"] != "refs/tags/" + tag:
        raise ValueError(f"Unverified upstream tag {project.repository} {tag}")
    fixes = {}
    commits = {}
    while True:
        page = request(OSV, query)
        if not isinstance(page, dict) or page.keys() - {"vulns", "next_page_token"}:
            raise ValueError("Unexpected OSV response")
        for advisory in page.get("vulns", []):
            ids = [c for c in [advisory["id"], *advisory.get("aliases", [])] if re.fullmatch(CVE, c)]
            for cve in ids:
                fixes.setdefault(cve, set())
                for affected in advisory.get("affected", []):
                    for span in affected.get("ranges", []):
                        repo = span.get("repo", "").removesuffix(".git").lower()
                        if span["type"] == "GIT" and repo == repo_url[:-4].lower():
                            commits.setdefault(cve, set()).update(e["fixed"] for e in span["events"] if "fixed" in e)
        if not page.get("next_page_token"):
            break
        query["page_token"] = page["next_page_token"]
    for product in project.products:
        for advisory in nvd_records(product, version):
            cve = advisory["id"]
            for config in advisory.get("configurations", []):
                for node in config["nodes"]:
                    for match in node["cpeMatch"]:
                        if not matches_product(match, product, version):
                            continue
                        candidates = fixes.setdefault(cve, set())
                        end = match.get("versionEndExcluding", "")
                        if re.fullmatch(VERSION, end):
                            candidates.add(end)
    return fixes, commits


def nvd_records(product, version):
    start = 0
    while True:
        query = urlencode({"virtualMatchString": f"cpe:2.3:a:{product}:{version}", "startIndex": start})
        page = request(f"{NVD}?{query}")
        records = page["vulnerabilities"]
        if page["startIndex"] != start:
            raise ValueError("Unexpected NVD page offset")
        yield from (entry["cve"] for entry in records)
        start += len(records)
        if start >= page["totalResults"]:
            break
        if not records:
            raise ValueError("Incomplete NVD response")


def matches_product(match, product, version):
    fields = match["criteria"].split(":")
    if not match["vulnerable"] or ":".join(fields[3:5]) != product or fields[5] not in ("*", version):
        return False
    current = number(version)
    for field in ("versionStartIncluding", "versionStartExcluding", "versionEndIncluding", "versionEndExcluding"):
        if field not in match:
            continue
        bound = match[field]
        if not re.fullmatch(VERSION, bound):
            raise ValueError(f"Unsupported NVD range for {product}: {bound}")
        limit = number(bound)
        if field == "versionStartIncluding" and current < limit:
            return False
        if field == "versionStartExcluding" and current <= limit:
            return False
        if field == "versionEndIncluding" and current > limit:
            return False
        if field == "versionEndExcluding" and current >= limit:
            return False
    return True


def number(version):
    return tuple(int(part) for part in version.split(".")) + (0,) * (3 - version.count("."))


@cache
def release_versions(project):
    versions = set()
    for tag in github_pages(GITHUB + project.repository + "/tags"):
        match = re.fullmatch(re.escape(project.tag_prefix) + f"({VERSION})", tag["name"])
        if match:
            versions.add(match[1])
    if not versions:
        raise ValueError(f"No release tags recognized for {project.repository}")
    return sorted(versions, key=number)


@cache
def contains_fix(project, tag, fix):
    url = f"{GITHUB}{project.repository}/compare/{fix}...{tag}?per_page=1"
    return request(url)["status"] in ("ahead", "identical")


def issue_changes(url, issues, pins, findings):
    existing = {}
    for issue in issues:
        if "pull_request" in issue or issue["user"]["login"] != "github-actions[bot]":
            continue
        marker = MARKER.search(issue["body"] or "")
        if marker:
            name, cve, fixed = marker.groups()
            existing[name, cve] = (issue, fixed)
    for name, advisories in findings.items():
        for cve, fixed in advisories.items():
            if not fixed or (name, cve) in existing:
                continue
            project = PROJECTS[name]
            body = (f"Dusky pins {project.repository} at {pins[name]}. "
                    f"The upstream fix is available in [{fixed}](https://github.com/{project.repository}/tree/{project.tag_prefix}{fixed}).\n\n"
                    f"[{cve}](https://www.cve.org/CVERecord?id={cve})\n\n"
                    f"<!-- dusky-vendor {name} {cve} fixed={fixed} -->")
            if name == "tf-psa-crypto":
                body += f"\n\nUpdate the Mbed TLS fork (pinned at {pins['mbedtls']}) to a release bundling the fix."
            yield "POST", url, {"title": f"Update {project.repository} for {cve}", "body": body}
    for (name, cve), (issue, fixed) in existing.items():
        if name not in findings or cve in findings[name]:
            continue
        project = PROJECTS[name]
        tag = project.tag_prefix + pins[name]
        if contains_fix(project, tag, project.tag_prefix + fixed):
            body = issue["body"] + f"\n\nVerified fixed in Dusky's pin {pins[name]}."
            yield "PATCH", f"{url}/{issue['number']}", {"state": "closed", "body": body}


def github_pages(url, query=""):
    page = 1
    while True:
        items = request(f"{url}?per_page=100&page={page}&{query}")
        if not isinstance(items, list):
            raise ValueError(f"Unexpected GitHub response for {url}")
        yield from items
        if len(items) < 100:
            break
        page += 1


def request(url, body=None, method=None, is_text=False):
    headers = {"User-Agent": "dusky-vendor-security"}
    if url.startswith(GITHUB) and os.environ.get("GITHUB_TOKEN"):
        headers["Authorization"] = "Bearer " + os.environ["GITHUB_TOKEN"]
    payload = None
    if body is not None:
        headers["Content-Type"] = "application/json"
        payload = json.dumps(body).encode()
    for attempt in range(3):
        if url.startswith(NVD):
            time.sleep(6.1)
        try:
            with urlopen(Request(url, payload, headers, method=method), timeout=30) as response:
                return response.read().decode() if is_text else json.load(response)
        except (URLError, TimeoutError) as error:
            if method or attempt == 2 or isinstance(error, HTTPError) and error.code not in (429, 500, 502, 503, 504):
                raise RuntimeError(f"{url}: {error}") from error
            time.sleep(2 ** attempt)


def report(message):
    print(message, flush=True)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a") as output:
            print(f"- {message}", file=output)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        report(f"Incomplete vendor audit: {error}")
        sys.exit(1)
