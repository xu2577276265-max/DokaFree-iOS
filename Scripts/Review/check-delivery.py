"""Audit copied CI results before promoting a three-pass build."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import zipfile


def revision(*args):
    return subprocess.check_output(["git", "rev-parse", *args], text=True).splitlines()


def inspect(run, commit, upgrade=False, ios27=False, compat=False):
    folder = Path("build").resolve() / ("run-" + run)
    artifacts = json.loads((folder / "artifacts.json").read_bytes())["artifacts"]
    receipt = {str(a["id"]): a for a in artifacts}
    for name in ["iphone", "xcode", "verification", "repeat"]:
        item = receipt[(folder / (name + ".ok")).read_text().strip()]
        assert item["workflow_run"]["head_sha"] == commit
        assert item["workflow_run"]["id"] == int(run)
    subprocess.run([sys.executable, "Scripts/Review/check-xcode.py", str(folder / "xcode/DokaFree-Xcode.zip"), commit], check=True)
    subprocess.run([sys.executable, "Scripts/Review/check-ipa.py", str(folder / "iphone/DokaFree-unsigned.ipa"), "ai"], check=True)
    v = folder / "verification"
    trees = (v / "source-trees.txt").read_text().splitlines()
    assert trees == revision(*(commit + ":" + p for p in ["DokaFree", "Tests", "UITests", "project.yml"]))
    assert trees == revision(*(f"HEAD:{p}" for p in ["DokaFree", "Tests", "UITests", "project.yml"]))
    expected = (v / "cases.txt").read_text().splitlines()
    assert len(expected) == len(set(expected)) >= 92
    declared = sorted(name for base in ["Tests", "UITests"]
        for p in Path(base).glob("*Tests.swift")
        for name in re.findall(r"func (test\w+)\(", p.read_text(encoding="utf8")))
    assert sorted(case.rsplit(" ", 1)[-1].rstrip("]") for case in expected) == declared
    for essential in ["testRomyPortraitGuidance", "testFullLengthPortraitWithFeetVisible",
                      "testVisionChangesWithPhotoContent", "testOfflineAnalysisAndRecommendation",
                      "testAutoZoomWaitsForStableSinglePersonAndReservesHeadroom",
                      "testVoiceWaitsAndPitchGuidanceDoesNotLock", "testReadPrintedCard",
                      "testLandscape", "testNightSkyline", "testPortrait",
                      "testControlNeedsSameLabelsConfidencesAndScore",
                      "testFeatureEstimateRejectsBlackFrameWarmTableAndEmptyRim",
                      "testSilhouetteCanGuideDistanceButNeverCertifiesAnkles",
                      "testAutoZoomNeverChangesAGreenCompositionOrFollowsAWalkingSubject",
                      "testPinChangePlacementAndRelease", "testPinSuspendsOnAmbiguityAndNeverReassignsAfterLoss",
                      "testSixPortraitStylesOnSameOriginal", "testCameraStylesAndSeparateFlash",
                      "testStudioCompareApplyAndRestore", "testOfferPortraitCropThenRestoreOriginal",
                      "testSeparateBusySideFromFaceAndPole", "testCompareThreePlansAndRespectUserChoice",
                      "testShoulderWristAndAnglePriority", "testRotationInvariantEyelidsAndAmbiguity",
                      "testBlinkBlurAndShakeRejectLockWithoutLosingPrimaryCue",
                      "testOneShotFiresOnceThenCannotRepeat", "testTriggerRejectsEveryUnsafeConditionAndLongFrameGaps",
                      "testTriggerCannotFollowAnotherFaceEvenWithPin", "testObstructionCannotShowGreenOrFire",
                      "testBlinkOrFocusAtLastInstantStartsANewCountdown",
                      "testOneBlinkPreservesPositionButNeverGrantsShutterPermission",
                      "testVirtualCameraCrossoverAndLowLightPolicy", "testRomySmartPlanAndOneShotGuard",
                      "testRomyBurstAlternatives", "testBurstRanksRealPortraitAboveDefocusAndDarkness",
                      "testMissingEyeRecoveryMatchesOnlyCurrentFace",
                      "testEyeTargetFollowsSubjectMotionButRejectsLandmarkJumps",
                      "testMissingOrImplausibleEyesCannotReuseAnOpenReading",
                      "testChromaProtectionKeepsFilmOutsideFaceAndRespectsMonochrome",
                      "testSideFillOnlyLiftsShadedCheek", "testRomyLocalizedColorOnPublicPortrait"]:
        assert any(case.endswith(" " + essential + "]") for case in expected), essential
    summary = []
    screens = set()
    end = 0
    target_identity = None
    upgrade_info = None
    evidence = folder / "DokaFree-rounds.zip"
    with zipfile.ZipFile(evidence, "w", zipfile.ZIP_DEFLATED) as archive:
        if upgrade:
            def app_receipt(stage):
                p=v/(stage+'-update.txt')
                archive.write(p,'update/'+p.name)
                output=p.read_text(encoding='utf8')
                if stage=='after':
                    assert 'Original app replaced. Persistent test file retained.' in output
                line=next(line for line in output.splitlines() if line.startswith(stage+' '))
                result=json.loads(line.split(' ',1)[1])
                assert re.fullmatch('[0-9a-f]{64}',result['executable'])
                return result
            old,new=app_receipt('before'),app_receipt('after')
            assert (old['version'],old['build'])==('1.0.0','1')
            assert (new['version'],new['build'])==('1.5.0','7')
            assert new['executable']!=old['executable']
            upgrade_info=dict(old=old,new=new,persistentTestFile=True)
            archive.write(v/'screens/00-original-simulator.png','update/00-original-simulator.png')
        for n, directory in enumerate([v, folder / "repeat/pass-2", folder / "repeat/pass-3"], 1):
            data = json.loads((directory / "summary.json").read_bytes())
            assert data["result"] == "Passed" and data["passedTests"] == data["totalTestCount"] == len(expected)
            assert data["failedTests"] == data["skippedTests"] == data["expectedFailures"] == 0
            assert data["startTime"] >= end and data["finishTime"] > data["startTime"]
            end = data["finishTime"]
            assert (directory / "cases.txt").read_text().splitlines() == expected
            log = (directory / "tests.txt").read_text(encoding="utf-8",errors="replace")
            device = data["devicesAndConfigurations"][0]["device"]
            assert device["modelName"] == ("iPhone 16 Pro" if compat else "iPhone 12 Pro Max")
            assert device["osVersion"].startswith("18." if upgrade or compat else ("27." if ios27 else "26."))
            derived = re.search(r'-derivedDataPath (\S+)',log)[1]
            if target_identity is None:
                target_identity = (device["deviceId"], derived)
            assert target_identity == (device["deviceId"], derived)
            assert "test-without-building" in log and f"pass-{n}." in log
            assert re.search(r"^\*\* TEST (?:EXECUTE )?SUCCEEDED \*\*$",log,re.M)
            assert log.count("Romy framing passed: half, close, full, half")==1
            reading=re.search(r"Romy framing passed: half, close, full, half (\S+) (\d+) (\d+) ([^\n]+)",log)
            assert reading and 0<int(reading[2])<=100 and 0<int(reading[3])<=100
            assert abs(int(reading[2])-int(reading[3]))<=2 and '脚' not in reading[4]
            paths = re.findall(r"Analysis path (coffee|landscape|night) (feature estimate|native Vision)", log)
            assert len(paths)==3 and {p[0] for p in paths}=={'coffee','landscape','night'}
            assert len({p[1] for p in paths})==1
            assert sorted(re.findall(r"Test Case '([^']+)' passed", log)) == expected
            assert "Test Case '" in log and not re.search(r"Test Case '[^']+' failed", log)
            pics = {p.name for p in (directory / "screens").glob("[0-9][0-9]-*.png")}
            if n == 1 and upgrade:
                pics.remove('00-original-simulator.png')
            assert {int(p[:2]) for p in pics} == set(range(1,19)) | set(range(29,41))
            if n == 1:
                screens = pics
            assert pics == screens
            subprocess.run([sys.executable, "Scripts/Review/inspect-evidence.py", str(directory / "screens"),
                            str(directory / "screens-report.json")], check=True, stdout=subprocess.DEVNULL)
            assert device['platform'] == 'iOS Simulator'
            if n > 1:
                assert (summary[0]['model'],summary[0]['os'],summary[0]['architecture']) == (
                    device['modelName'],device['osVersion'],device['architecture'])
            info = json.loads((directory/"screens-report.json").read_bytes())
            assert len({info[k]["sha256"] for k in pics}) == len(pics)
            assert (info['16-portrait-print.png']['width'],info['16-portrait-print.png']['height'])==(1096,704)
            summary.append(dict(passNumber=n, passed=len(expected), skipped=0, failed=0, screenshots=len(pics),
                                start=data["startTime"], end=end,
                                model=device["modelName"], os=device["osVersion"], architecture=device["architecture"],
                                framingReturn=True,tracking=reading[1],halfBefore=int(reading[2]),
                                halfAfter=int(reading[3]),cue=reading[4].strip(),
                                mode='local features' if 'Analysis path coffee feature estimate' in log else 'Vision'))
            for item in ["summary.json", "cases.txt", "screens-report.json", "tests.txt", "device.txt"]:
                archive.write(directory / item, f"pass-{n}/" + item)
            for name in sorted(pics):
                archive.write(directory / "screens" / name, f"pass-{n}/screens/" + name)
        record = dict(run=run, commit=commit, passes=summary,
                      ipaSHA256=hashlib.sha256((folder / "iphone/DokaFree-unsigned.ipa").read_bytes()).hexdigest())
        if upgrade_info is not None:
            record['update'] = upgrade_info
        (folder / "rounds.json").write_text(json.dumps(record,indent=2),encoding="utf8")
        archive.write(folder / "rounds.json", "rounds.json")
    with zipfile.ZipFile(evidence) as archive:
        assert archive.testzip() is None
    print(json.dumps(record,indent=2))


if __name__ == "__main__":
    opts = argparse.ArgumentParser()
    opts.add_argument("run")
    opts.add_argument("commit")
    opts.add_argument("--upgrade", action="store_true")
    opts.add_argument("--ios27", action="store_true")
    opts.add_argument("--compat", action="store_true")
    args = opts.parse_args()
    assert args.run.isdigit() and re.fullmatch("[0-9a-f]{40}", args.commit)
    assert sum([args.upgrade,args.ios27,args.compat])<=1
    inspect(args.run, args.commit, args.upgrade, args.ios27, args.compat)
