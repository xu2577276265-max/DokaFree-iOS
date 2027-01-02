"""Review published Actions artifacts on a disposable runner in their own repository.

Only compact measurement summaries go in the log. Original screenshots stay in
Actions storage. Never run any program or source from the downloaded archives.
"""
import hashlib
from datetime import datetime
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import urllib.request
import zipfile

from source_identity import same_app
from compact import bundle

BUILD = Path("build").resolve()
HERE = Path(__file__).resolve().parent
OUT = BUILD / "review"
GALLERY = BUILD / "gallery"
ARTIFACTS = {
    "iphone": "DokaFree-iOS-IPA", "xcode": "DokaFree-Xcode",
    "verification": "DokaFree-verification", "repeat": "DokaFree-repeat-tests",
    "native": "DokaFree-native-vision", "photos": "DokaFree-photos",
    "picker": "DokaFree-picker", "metal": "DokaFree-metal",
    "updategrid": "DokaFree-update",
    "sequence": "DokaFree-sequence", "fullsize": "DokaFree-fullsize",
}
SYSTEMS = {"ios26": [], "ios26Intel": [], "ios27": ["--ios27"], "compat": ["--compat"], "up": ["--upgrade"]}
EXTRA = {"nativeArm": "native", "nativeIntel": "native", "metal27": "metal", "picker27": "picker",
         "grid26": "updategrid", "grid27": "updategrid",
         "photos": "photos", "sequence": "sequence", "fullsize": "fullsize", "metal": "metal", "picker": "picker"}


def read(path):
    return json.loads(path.read_bytes())


def save(path, obj):
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + "\n", encoding="utf8")


def api(path, token, raw=False):
    repo = os.environ["GITHUB_REPOSITORY"]
    assert re.fullmatch(r"[\w.-]+/[\w.-]+", repo)
    if re.fullmatch(r"check-runs/[0-9]+/annotations", path):
        url = "https://api.github.com/repos/" + repo + "/" + path
    else:
        url = "https://api.github.com/repos/" + repo + "/actions/" + path
    req = urllib.request.Request(url, headers={"Accept": "application/vnd.github+json"})
    # Artifact storage has its own temporary download URL. Do not forward a token.
    req.add_unredirected_header("Authorization", "Bearer " + token)
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=90) as response:
                payload = response.read(120_000_001)
                assert len(payload) <= 120_000_000
                return payload if raw else json.loads(payload)
        except OSError as exc:
            if attempt == 2:
                raise RuntimeError("Actions request failed for " + path) from None
            time.sleep(2 ** attempt)


def wait_for_updates(inputs, token):
    """Wait only for the two pinned, already submitted tests in this build."""
    pending = {tag: inputs[tag] for tag in ("grid26", "grid27") if tag in inputs}
    deadline = time.monotonic() + 60 * 60
    while pending:
        for tag, number in list(pending.items()):
            assert re.fullmatch("[1-9][0-9]+", number)
            run = api("runs/" + number, token)
            assert run["id"] == int(number)
            assert run["head_repository"]["full_name"] == os.environ["GITHUB_REPOSITORY"]
            assert run["head_branch"] == "verify/update" + tag[-2:]
            print("Upgrade input", tag, number, run["status"], run["conclusion"], flush=True)
            if run["status"] == "completed":
                assert run["conclusion"] == "success", (tag, number, run["conclusion"])
                del pending[tag]
        if pending:
            if time.monotonic() >= deadline:
                raise TimeoutError("Unfinished upgrade inputs: " + str(pending))
            time.sleep(45)


def current_uploads(meta, listing, job):
    """A rerun shares its run ID and artifact names with earlier failed attempts."""
    assert job["run_id"] == meta["id"] and job["head_sha"] == meta["head_sha"]
    # The attempt-specific jobs endpoint doesn't always echo the attempt number.
    assert job.get("run_attempt", meta["run_attempt"]) == meta["run_attempt"]
    assert job["status"] == "completed" and job["conclusion"] == "success"
    start = datetime.fromisoformat(job["started_at"])
    finish = datetime.fromisoformat(job["completed_at"])
    assert start <= finish and start.tzinfo and finish.tzinfo
    artifacts = [a for a in listing["artifacts"]
                 if start <= datetime.fromisoformat(a["created_at"]) <= finish]
    return {"total_count": len(artifacts), "artifacts": artifacts,
            "job": job["id"], "attempt": meta["run_attempt"]}


def retrieve(run, keys, token):
    assert re.fullmatch("[1-9][0-9]+", run)
    meta = api("runs/" + run, token)
    assert meta["id"] == int(run) and meta["conclusion"] == "success", (run, meta["conclusion"])
    assert meta["head_repository"]["full_name"] == os.environ["GITHUB_REPOSITORY"]
    sha = meta["head_sha"]
    assert re.fullmatch("[a-f0-9]{40}", sha)
    subprocess.run(["git", "merge-base", "--is-ancestor", sha, "HEAD"], check=True)
    folder = BUILD / ("run-" + run)
    folder.mkdir(parents=True, exist_ok=True)
    listing = api("runs/" + run + "/artifacts?per_page=100", token)
    assert listing["total_count"] == len(listing["artifacts"])
    if meta["run_attempt"] > 1:
        [job] = api("runs/%s/attempts/%d/jobs" % (run, meta["run_attempt"]), token)["jobs"]
        listing = current_uploads(meta, listing, job)
        print("Successful retry", run, listing["attempt"], listing["job"], flush=True)
    save(folder / "artifacts.json", listing)
    for key in keys:
        [item] = [a for a in listing["artifacts"] if a["name"] == ARTIFACTS[key] and not a["expired"]]
        assert item["workflow_run"]["head_sha"] == sha and item["workflow_run"]["id"] == int(run)
        archive = api("artifacts/%d/zip" % item["id"], token, raw=True)
        assert len(archive) == item["size_in_bytes"]
        assert item["digest"] == "sha256:" + hashlib.sha256(archive).hexdigest()
        dest = folder / key
        with zipfile.ZipFile(io.BytesIO(archive)) as z:
            files = z.infolist()
            assert 0 < len(files) <= 512 and sum(f.file_size for f in files) < 300_000_000
            assert len({f.filename for f in files}) == len(files)
            for f in files:
                assert (dest / f.filename).resolve().is_relative_to(dest)
                assert (f.external_attr >> 28) != 10
            assert z.testzip() is None
            z.extractall(dest)
        (folder / (key + ".ok")).write_text(str(item["id"]))
    return sha, folder


def check(name, *args):
    subprocess.run([sys.executable, str(HERE / ("check-" + name + ".py")), *args],
                   check=True, stdout=subprocess.DEVNULL)


def save_gallery(path):
    assert path.is_file()
    assert re.fullmatch(r"\d\d-[a-z0-9-]+\.png", path.name), path.name
    assert not (GALLERY / path.name).exists()
    shutil.copyfile(path, GALLERY / path.name)


def project_receipt(path):
    """Record the generated project and check membership in the sources phases."""
    with zipfile.ZipFile(path) as archive:
        names = [k for k in archive.namelist() if not k.endswith("/")]
        project = {k: hashlib.sha256(archive.read(k)).hexdigest() for k in names
                   if k.startswith("DokaFree.xcodeproj/")}
        data = archive.read("DokaFree.xcodeproj/project.pbxproj").decode()
        sources = [Path(k).name for k in names if k.startswith(("DokaFree/", "Tests/", "UITests/"))
                   and k.endswith(".swift") and k != "Tests/CompositionCoreTest.swift"]
    assert len(sources) == len(set(sources))
    phases = data.split("/* Begin PBXSourcesBuildPhase section */")[1].split(
        "/* End PBXSourcesBuildPhase section */")[0]
    assert phases.count(" in Sources */") == len(sources)
    members = {}
    for filename in sorted(sources):
        key = re.escape(filename)
        [ref] = re.findall(r"([0-9A-F]{24}) /\* " + key + r" \*/ = \{isa = PBXFileReference;", data)
        [entry] = re.findall(r"([0-9A-F]{24}) /\* " + key +
                             r" in Sources \*/ = \{isa = PBXBuildFile; fileRef = " + ref + " ", data)
        assert phases.count(entry + " /* " + filename + " in Sources */,") == 1
        members[filename] = [ref, entry]
    return dict(files=project, swift=members)


def verify_simulator(tag, run, commit, directory):
    check("delivery", run, commit, *SYSTEMS[tag])
    check("offline", run, commit)
    record = read(directory / "rounds.json")
    assert record["ipaSHA256"] == read(directory / "offline-report.json")["ipaSHA256"]
    report = OUT / tag
    report.mkdir()
    for file in ["rounds.json", "offline-report.json"]:
        shutil.copyfile(directory / file, report / file)
    first = directory / "verification"
    restart = first / "first-startup.txt"
    record["startupRetry"] = restart.exists()
    if restart.exists():
        content = restart.read_text(errors="replace")
        assert re.search(r"Timed out waiting for AX loaded notification|Timed out while loading Accessibility\.", content)
        assert re.search(r"Executed ([4-9]\d|[1-9]\d{2,}) tests, with 0 failures", content)
        assert not re.search(r"Test Case '.*DokaFreeUITests\.|Test Case '.*' failed|XCTAssert.*failed", content)
    record["casesSHA256"] = hashlib.sha256((first / "cases.txt").read_bytes()).hexdigest()
    for n, row in enumerate(record["passes"], 1):
        part = first if n == 1 else directory / "repeat" / f"pass-{n}"
        for f in ["summary.json", "screens-report.json", "cases.txt"]:
            shutil.copyfile(part / f, report / f"pass-{n}-{f}")
        screens = read(part / "screens-report.json")
        row["imagesSHA256"] = hashlib.sha256((part / "screens-report.json").read_bytes()).hexdigest()
        row["arcY"] = [screens[f"{i}-portrait-{kind}.png"]["targetArc"]["y"]
                       for i, kind in [(12, "guide"), (14, "close"), (15, "full")]]
        row["gradeChange"] = screens["16-portrait-print.png"]["grade"]["mean_channel_difference"]
        row["styles"] = screens["30-portrait-styles.png"]["versusClassic"]
        row["closestStylePair"] = screens["30-portrait-styles.png"]["closest"]
        row["faceAreas"] = screens["30-portrait-styles.png"]["faceAreas"]
        row["previewGrade"] = screens["33-style-graded.png"]["preview"]
        row["cropWidthRatio"] = screens["35-portrait-crop.png"]["widthRatio"]
        row["alternateFrameChange"] = screens["39-burst-alternate.png"]["preview"]
        row["colorOnFace"] = screens["40-portrait-light.png"]["face"]
        row["colorElsewhere"] = screens["40-portrait-light.png"]["background"]
    if tag == "up":
        for f in ["before-update.txt", "after-update.txt"]:
            shutil.copyfile(first / f, report / f)
    return record


def main():
    assert __debug__ and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
    assert os.environ.get("GITHUB_ACTIONS") == "true"
    token = os.environ.pop("REVIEW_TOKEN")
    config = read(HERE / "runs.json")
    # Only inspect infrastructure cancellations with zero started steps.
    # These jobs must never contribute to a test result.
    for number in config.pop("unstarted", []):
        assert isinstance(number, int)
        jobs = api("runs/%d/jobs" % number, token)["jobs"]
        for item in jobs:
            if item.get("steps") or item["conclusion"] != "cancelled":
                continue
            try:
                notices = api("check-runs/%d/annotations" % item["id"], token)
            except RuntimeError:
                notices = []
            print("Queue diagnostic", number, item.get("labels"), item.get("created_at"), item.get("completed_at"),
                  [n["message"][:260] for n in notices])
    assert not set(config) - set(SYSTEMS) - set(EXTRA) - {"package"}
    OUT.mkdir(parents=True)
    GALLERY.mkdir()
    primary = str(config.pop("package"))
    inputs = {tag: str(n) for tag, n in config.items()}
    assert len(set(inputs.values())) == len(inputs)
    wait_for_updates(inputs, token)
    commits = {}
    if primary not in inputs.values():
        commits[primary], _ = retrieve(primary, ["iphone", "xcode"], token)
        check("offline", primary, commits[primary])
    for tag, run in inputs.items():
        print("Checking source and digest", tag, run, flush=True)
        keys = ["iphone", "xcode", "verification", "repeat"] if tag in SYSTEMS else [EXTRA[tag]]
        commits[run], _ = retrieve(run, keys, token)
    assert primary in commits
    main_sha = commits[primary]
    same_app(main_sha, "HEAD")
    result = {"package": primary, "sha": main_sha, "audit": os.environ["GITHUB_RUN_ID"]}
    for tag, run in inputs.items():
        print("Reviewing", tag, run, flush=True)
        directory = BUILD / ("run-" + run)
        if tag in SYSTEMS:
            result[tag] = verify_simulator(tag, run, commits[run], directory)
            if run == primary:
                result["project"] = project_receipt(directory / "xcode/DokaFree-Xcode.zip")
                for path in sorted((directory / "verification/screens").glob("[0-9][0-9]-*.png")):
                    save_gallery(path)
        else:
            part = EXTRA[tag]
            check(part, run, commits[run] if part == "native" else primary)
            record = read(directory / (part + "-report.json"))
            if part == "native":
                host = (directory / "native/host.txt").read_text().splitlines()
                assert host[0] == ("arm64" if tag == "nativeArm" else "x86_64") and host[1].startswith("26.")
                record["host"] = host
            elif part == "updategrid":
                major = "27." if tag == "grid27" else "26."
                assert all(p["os"].startswith(major) for p in record["passes"])
            elif tag == "photos":
                for case in record["passes"][0]:
                    save_gallery(directory / "photos" / case["screenshot"])
            elif part in ("picker", "metal", "sequence"):
                if part in ("picker", "metal"):
                    major = "27." if tag.endswith("27") else "26."
                    assert all(p["os"].startswith(major) for p in record["passes"])
                # Both runtimes are measured independently. Keep only one
                # first-pass example per feature for the small desktop copy.
                prefer27 = inputs.get("ios27") == primary or part not in inputs
                choice = part + "27" if prefer27 and part + "27" in inputs else part
                record["inGallery"] = tag == choice
                if tag == choice:
                    for path in sorted((directory / part / "pass-1").glob("[0-9][0-9]-*.png")):
                        save_gallery(path)
            result[tag] = record
        save(OUT / (tag + ".json"), result[tag])
    hashes = {result[tag]["casesSHA256"] for tag in SYSTEMS if tag in inputs}
    assert len(hashes) <= 1
    if "ios26Intel" in inputs:
        assert all(p["architecture"]=="x86_64" for p in result["ios26Intel"]["passes"])
        assert all(p["architecture"]=="arm64" for p in result["ios26"]["passes"])
    result["screens"] = {f.name: hashlib.sha256(f.read_bytes()).hexdigest() for f in GALLERY.glob("*.png")}
    save(OUT / "report.json", result)
    bundle(result, OUT, GALLERY, BUILD / ("run-" + primary) / "iphone/DokaFree-unsigned.ipa")
    # Each line is a separate, readable record. The desktop needs no binary download.
    for key, obj in result.items():
        print("DOKA_RESULT", key, json.dumps(obj, ensure_ascii=False, separators=(",", ":")))
    print("DOKA_REVIEW_OK", os.environ["GITHUB_RUN_ID"])


if __name__ == "__main__":
    main()
