"""Exercise the archive privacy checks without signing, credentials or a device."""
from copy import deepcopy
from pathlib import Path
import runpy

pipeline = runpy.run_path(str(Path(__file__).with_name("testflight.py")))
check = pipeline["check_privacy"]
phone = pipeline["plist"](Path("Phone/PrivacyInfo.xcprivacy"))
watch = pipeline["plist"](Path("Watch/PrivacyInfo.xcprivacy"))
prefs = {"_OBJC_CLASS_$_NSUserDefaults"}
symbols = prefs | {"_fstat", "_lstat"}
check(phone, symbols, "Phone")
check(watch, set(), "Watch")


def reject(manifest, imports):
    try:
        check(manifest, imports, "Sample")
    except SystemExit as error:
        if str(error).startswith("TestFlight: Sample:"):
            return
        raise
    raise AssertionError("accepted inconsistent declaration")


reject(watch, symbols)
reject(phone, set())
reject(phone, prefs)
reject(phone, symbols - prefs)
reject(dict(phone, NSPrivacyTracking=True), symbols)
reject(dict(phone, NSPrivacyTrackingDomains=["example.invalid"]), symbols)
reject(dict(phone, NSPrivacyCollectedDataTypes=[{}]), symbols)
entries = phone["NSPrivacyAccessedAPITypes"]
reject(dict(phone, NSPrivacyAccessedAPITypes=entries + entries), symbols)
for index, entry in enumerate(entries):
    for reason in entry["NSPrivacyAccessedAPITypeReasons"]:
        altered = deepcopy(phone)
        altered["NSPrivacyAccessedAPITypes"][index]["NSPrivacyAccessedAPITypeReasons"].remove(reason)
        reject(altered, symbols)
print("PASS: archive privacy checks")
