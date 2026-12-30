"""Generate a disposable three-target Xcode project for the native archive pipeline."""
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys


def require(ok, reason):
    if not ok:
        raise SystemExit("TestFlight: " + reason)


def plist(path):
    with path.open("rb") as stream:
        return plistlib.load(stream)


# The Watch app needs an App ID and profile of its own on the team. DESKDASH_WITHOUT_WATCH=1 leaves it out of an
# archive, for a team that has not registered them.
WATCH = os.environ.get("DESKDASH_WITHOUT_WATCH") != "1"


def generate(out, app, team, number, revision, shared):
    require(re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", app), "invalid bundle ID")
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "invalid team")
    require(re.fullmatch(r"[1-9][0-9]{0,3}(?:\.[0-9]{1,2}){0,2}", number), "invalid build number")
    project = out / "deskdash.xcodeproj"
    project.mkdir()
    objects = {}

    def obj(isa, **fields):
        key = f"{len(objects)+1:024X}"
        objects[key] = dict(isa=isa, **fields)
        return key

    def configs(**settings):
        cfg = obj("XCBuildConfiguration", name="Release", buildSettings=settings)
        return obj("XCConfigurationList", buildConfigurations=[cfg], defaultConfigurationName="Release",
                   defaultConfigurationIsVisible="0")

    files = {}

    def ref(path, kind):
        path = str(path)
        if path not in files:
            files[path] = obj("PBXFileReference", path=path, lastKnownFileType=kind, sourceTree="<group>")
        return files[path]

    def phase(kind, refs, **fields):
        return obj(kind, files=[obj("PBXBuildFile", fileRef=r) for r in refs],
                   buildActionMask="2147483647", runOnlyForDeploymentPostprocessing="0", **fields)

    icons = out / "Icons.xcassets/AppIcon.appiconset"
    icons.mkdir(parents=True)
    for source, fmt, dest in [(Path("Widget/Icon/artwork-1024.png"), "jpeg", out/"icon.jpg"),
                              (out/"icon.jpg", "png", icons/"icon.png")]:
        subprocess.run(["sips", "-s", "format", fmt, source, "--out", dest], check=True, stdout=subprocess.DEVNULL)
    (icons/"Contents.json").write_text(json.dumps(dict(
        images=[dict(filename="icon.png", idiom="universal", platform="ios", size="1024x1024")],
        info=dict(author="deskdash", version=1))))
    resources = [ref(p.resolve(), "folder") for p in sorted(Path("Widget/Words").glob("*.lproj"))]
    watch_resources = resources + [ref(Path("Watch/PrivacyInfo.xcprivacy").resolve(), "text.xml")]
    resources.append(ref(Path("Phone/PrivacyInfo.xcprivacy").resolve(), "text.xml"))
    common = [Path(p) for p in shared] + [Path("Widget/Extension/" + name + ".swift") for name in ("Demo", "ReportSignal")]
    for directory in ("Shared", "Widgets"):
        common.extend(sorted(Path("Phone", directory).glob("*.swift")))
    commit_date = subprocess.check_output(["git", "log", "-1", "--format=%ct"], text=True).strip()
    container = "iCloud." + app
    group = team + "." + app + ".shared"
    products = []
    targets = []
    watch_id = app + ".watchkitapp"
    watch_icons = out / "Watch.xcassets/AppIcon.appiconset"
    watch_icons.mkdir(parents=True)
    (watch_icons/"icon.png").write_bytes((icons/"icon.png").read_bytes())
    (watch_icons/"Contents.json").write_text(json.dumps(dict(
        images=[dict(filename="icon.png", idiom="universal", platform="watchos", size="1024x1024")],
        info=dict(author="deskdash", version=1))))
    version = plist(Path("Phone/App-Info.plist"))["CFBundleShortVersionString"]
    watch = dict(CFBundleIdentifier=watch_id, CFBundleExecutable="DeskDashWatch", CFBundleName="DeskDash", CFBundleDisplayName="DeskDash",
                 CFBundlePackageType="APPL", CFBundleVersion=number, CFBundleShortVersionString=version,
                 WKApplication=True, WKCompanionAppBundleIdentifier=app, DeskdashCommit=revision,
                 CFBundleLocalizations=["en", "zh-Hant", "ja"])
    (out/"Watch.plist").write_bytes(plistlib.dumps(watch))
    watch_sources = [Path(p) for p in shared] + sorted(Path("Watch").glob("*.swift"))
    watch_phases = [phase("PBXSourcesBuildPhase", [ref(p.resolve(), "sourcecode.swift") for p in watch_sources]),
                    phase("PBXFrameworksBuildPhase", []),
                    phase("PBXResourcesBuildPhase", watch_resources + [ref("Watch.xcassets", "folder.assetcatalog")])]
    watch_product = obj("PBXFileReference", path="DeskDashWatch.app", explicitFileType="wrapper.application",
                        sourceTree="BUILT_PRODUCTS_DIR")
    watch_config = configs(INFOPLIST_FILE="Watch.plist", PRODUCT_BUNDLE_IDENTIFIER=watch_id,
                           PRODUCT_NAME="DeskDashWatch", SDKROOT="watchos", SUPPORTED_PLATFORMS="watchos watchsimulator",
                           WATCHOS_DEPLOYMENT_TARGET="10.0", TARGETED_DEVICE_FAMILY="4", SKIP_INSTALL="YES",
                           CURRENT_PROJECT_VERSION=number, MARKETING_VERSION=version,
                           ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon", LD_RUNPATH_SEARCH_PATHS="@executable_path/Frameworks")
    watch_target = obj("PBXNativeTarget", name="DeskDashWatch", productName="DeskDashWatch", productReference=watch_product,
                       productType="com.apple.product-type.application", buildConfigurationList=watch_config,
                       buildPhases=watch_phases, buildRules=[], dependencies=[])
    for widget in (True, False):
        name = "DeskDashPhoneWidgets" if widget else "deskdash"
        ident = app + ".widgets" if widget else app
        info = plist(Path("Phone/Widgets-Info.plist" if widget else "Phone/App-Info.plist"))
        for k in ("DeskdashAppGroup", "UIDeviceFamily", "MinimumOSVersion"):
            info.pop(k, None)
        info.update(CFBundleIdentifier=ident, CFBundleVersion=number, DeskdashCommit=revision,
                    DeskdashCommitDate=commit_date, DeskdashKeychainGroup=group,
                    CFBundleLocalizations=["en", "zh-Hant", "ja"])
        (out/(name+".plist")).write_bytes(plistlib.dumps(info))
        entitlements = {"keychain-access-groups": [group],
                        "com.apple.developer.icloud-container-identifiers": [container],
                        "com.apple.developer.ubiquity-container-identifiers": [container],
                        "com.apple.developer.icloud-services": ["CloudDocuments"]}
        (out/(name+".entitlements")).write_bytes(plistlib.dumps(entitlements))
        sources = common if widget else common + sorted(Path("Phone/App").glob("*.swift")) + [Path("Widget/Host/DeviceReport.swift")]
        assets = resources if widget else resources + [ref("Icons.xcassets", "folder.assetcatalog")]
        phases = [phase("PBXSourcesBuildPhase", [ref(p.resolve(), "sourcecode.swift") for p in sources]),
                  phase("PBXFrameworksBuildPhase", []), phase("PBXResourcesBuildPhase", assets)]
        dependencies = []
        settings = dict(INFOPLIST_FILE=name+".plist", PRODUCT_BUNDLE_IDENTIFIER=ident, PRODUCT_NAME=name,
                        CODE_SIGN_ENTITLEMENTS=name+".entitlements", CURRENT_PROJECT_VERSION=number,
                        MARKETING_VERSION=info["CFBundleShortVersionString"])
        if widget:
            settings.update(APPLICATION_EXTENSION_API_ONLY="YES", SKIP_INSTALL="YES",
                            LD_RUNPATH_SEARCH_PATHS="@executable_path/Frameworks @executable_path/../../Frameworks")
        else:
            settings.update(ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon", SWIFT_ACTIVE_COMPILATION_CONDITIONS="WIDGET_PREVIEW",
                            LD_RUNPATH_SEARCH_PATHS="@executable_path/Frameworks", SKIP_INSTALL="NO")
            dependencies.append(obj("PBXTargetDependency", target=targets[0]))
            if WATCH:
                dependencies.append(obj("PBXTargetDependency", target=watch_target))
                phases.append(phase("PBXCopyFilesBuildPhase", [watch_product], dstPath="$(CONTENTS_FOLDER_PATH)/Watch",
                                    dstSubfolderSpec="16", name="Embed Watch Content"))
            phases.append(phase("PBXCopyFilesBuildPhase", [products[0]], dstPath="", dstSubfolderSpec="13",
                                name="Embed App Extensions"))
        products.append(obj("PBXFileReference", path=name+(".appex" if widget else ".app"),
                            explicitFileType="wrapper.app-extension" if widget else "wrapper.application",
                            sourceTree="BUILT_PRODUCTS_DIR"))
        targets.append(obj("PBXNativeTarget", name=name, productName=name, productReference=products[-1],
                           productType="com.apple.product-type." + ("app-extension" if widget else "application"),
                           buildConfigurationList=configs(**settings), buildPhases=phases, buildRules=[], dependencies=dependencies))
    if WATCH:
        products.append(watch_product)
        targets.append(watch_target)
    group_id = obj("PBXGroup", children=list(files.values()) + products, sourceTree="<group>")
    cfg = configs(ALWAYS_SEARCH_USER_PATHS="NO", SDKROOT="iphoneos", SUPPORTED_PLATFORMS="iphoneos iphonesimulator",
                  IPHONEOS_DEPLOYMENT_TARGET="17.0", TARGETED_DEVICE_FAMILY="1,2",
                  SWIFT_VERSION="5.0", SWIFT_OPTIMIZATION_LEVEL="-O", DEBUG_INFORMATION_FORMAT="dwarf-with-dsym",
                  CODE_SIGN_STYLE="Automatic", DEVELOPMENT_TEAM=team, SUPPORTS_MACCATALYST="NO")
    root = obj("PBXProject", mainGroup=group_id, targets=targets, buildConfigurationList=cfg, projectDirPath="",
               projectRoot="", compatibilityVersion="Xcode 14.0", developmentRegion="en", knownRegions=["en","ja","zh-Hant"])
    (project/"project.pbxproj").write_text(json.dumps(dict(archiveVersion="1", objectVersion="56", classes={},
                                                          objects=objects, rootObject=root), indent=2))


def check_privacy(manifest, symbols, name):
    # Targeted checks for direct imports in these products, not a full API audit.
    require(manifest.get("NSPrivacyTracking") is False and manifest.get("NSPrivacyTrackingDomains") == []
            and manifest.get("NSPrivacyCollectedDataTypes") == [], f"{name}: review data practices")
    expected = {}
    if "_OBJC_CLASS_$_NSUserDefaults" in symbols:
        expected["NSPrivacyAccessedAPICategoryUserDefaults"] = ["CA92.1"]
    if symbols.intersection({"_stat", "_lstat", "_fstat", "_fstatat"}):
        expected["NSPrivacyAccessedAPICategoryFileTimestamp"] = ["3B52.1", "C617.1"]
    entries = manifest.get("NSPrivacyAccessedAPITypes", [])
    declared = {entry["NSPrivacyAccessedAPIType"]: sorted(entry["NSPrivacyAccessedAPITypeReasons"])
                for entry in entries}
    require(len(entries) == len(declared) and declared == expected,
            f"{name}: review required reason APIs and privacy manifest")


def verify_privacy(bundle, executable, source):
    manifest = plist(bundle/"PrivacyInfo.xcprivacy")
    require(manifest == plist(Path(source)/"PrivacyInfo.xcprivacy"), f"{bundle.name}: privacy manifest")
    imports = subprocess.check_output(["xcrun", "nm", "-u", bundle/executable], text=True)
    symbols = {line.strip().split("$INODE")[0] for line in imports.splitlines()}
    check_privacy(manifest, symbols, bundle.name)


def verify(out, app, team, number, revision, signed):
    archive = out / "deskdash.xcarchive"
    meta = plist(archive/"Info.plist")["ApplicationProperties"]
    require(meta["ApplicationPath"] == "Applications/deskdash.app" and meta["CFBundleIdentifier"] == app,
            "unexpected archive product")
    require(bool(meta.get("SigningIdentity")) == signed, "unexpected archive signing state")
    if signed:
        require(meta.get("Team") == team, "wrong team")
    main = archive/"Products"/meta["ApplicationPath"]
    require((main/"Assets.car").is_file(), "missing icons")
    require(meta["CFBundleVersion"] == number, "archive build number mismatch")
    require(meta["Architectures"] == ["arm64"], "expected arm64 device build")
    widget = main/"PlugIns/DeskDashPhoneWidgets.appex"
    if WATCH:
        watch = main/"Watch/DeskDashWatch.app"
        watch_info = plist(watch/"Info.plist")
        for key, value in dict(CFBundleDisplayName="DeskDash", CFBundleIdentifier=app+".watchkitapp", WKCompanionAppBundleIdentifier=app,
                               WKApplication=True, UIDeviceFamily=[4], DTPlatformName="watchos", DeskdashCommit=revision,
                               CFBundleVersion=number, CFBundleShortVersionString=meta["CFBundleShortVersionString"]).items():
            require(watch_info.get(key) == value, f"incorrect Watch {key}")
        for path in ("DeskDashWatch", "Assets.car", "PrivacyInfo.xcprivacy", "en.lproj/Localizable.strings",
                     "zh-Hant.lproj/Localizable.strings", "ja.lproj/Localizable.strings"):
            require((watch/path).is_file(), f"missing Watch {path}")
        verify_privacy(watch, "DeskDashWatch", "Watch")
        require((archive/"dSYMs/DeskDashWatch.app.dSYM").is_dir(), "missing Watch symbols")
        if signed:
            subprocess.run(["codesign", "--verify", "--strict", watch], check=True)
    else:
        require(not (main/"Watch").exists(), "unexpected Watch app")
    for bundle in (main, widget):
        info = plist(bundle/"Info.plist")
        ident = app if bundle == main else app+".widgets"
        expected = dict(CFBundleDisplayName="DeskDash", UIDeviceFamily=[1, 2], CFBundleIdentifier=ident, CFBundleVersion=number, DeskdashCommit=revision,
                        CFBundleShortVersionString=meta["CFBundleShortVersionString"],
                        DeskdashKeychainGroup=team+"."+app+".shared", DTPlatformName="iphoneos")
        for key, value in expected.items():
            require(info.get(key) == value, f"{bundle.name}: incorrect {key}")
        require("DeskdashAppGroup" not in info, "simulator group in archive")
        if bundle == widget:
            require(info["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension",
                    "unexpected extension")
        else:
            require(set(info.get("UISupportedInterfaceOrientations~ipad", [])) ==
                    {"UIInterfaceOrientation" + suffix for suffix in
                     ("Portrait", "PortraitUpsideDown", "LandscapeLeft", "LandscapeRight")},
                    "incomplete iPad orientations")
            require("deskdash-phone" in info["CFBundleURLTypes"][0]["CFBundleURLSchemes"], "missing widget link")
        require((bundle/info["CFBundleExecutable"]).is_file(), "missing executable")
        require((archive/"dSYMs"/(bundle.name+".dSYM")).is_dir(), "missing debug symbols")
        for lang in ("en", "zh-Hant", "ja"):
            require((bundle/(lang+".lproj")/"Localizable.strings").is_file(), f"missing {lang}")
        verify_privacy(bundle, info["CFBundleExecutable"], "Phone")
        if signed:
            subprocess.run(["codesign", "--verify", "--strict", bundle], check=True)
            # Newer codesign defaults to a human-readable representation. Require a plist.
            data = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", bundle])
            require(data, f"{bundle.name}: no signed entitlements")
            ent = plistlib.loads(data)
            require(ent["application-identifier"] == team+"."+ident, "unexpected signed ID")
        else:
            ent = plist(out/(bundle.stem+".entitlements"))
        require(ent["keychain-access-groups"] == [expected["DeskdashKeychainGroup"]], "keychain group mismatch")
        for key in ("icloud-container-identifiers", "ubiquity-container-identifiers"):
            require(ent["com.apple.developer."+key] == ["iCloud."+app], f"wrong {key}")
        require("CloudDocuments" in ent["com.apple.developer.icloud-services"], "missing iCloud Drive")
    print(f"Verified {meta['CFBundleShortVersionString']} ({number}) · {revision} · {app} + widgets" + (" + Watch" if WATCH else ""))


if __name__ == "__main__":
    action, directory, *args = sys.argv[1:]
    if action == "generate":
        generate(Path(directory), *args[:4], args[4:])
    elif action in ("check", "signed"):
        verify(Path(directory), *args, signed=action == "signed")
    else:
        sys.exit("Unknown archive action")
