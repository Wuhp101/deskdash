"""Generate a disposable two-target Xcode project for the native archive pipeline."""
import json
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
    resources.append(ref(Path("Phone/PrivacyInfo.xcprivacy").resolve(), "text.xml"))
    common = [Path(p) for p in shared] + [Path("Widget/Extension/" + name + ".swift") for name in ("Demo", "ReportSignal")]
    for directory in ("Shared", "Widgets"):
        common.extend(sorted(Path("Phone", directory).glob("*.swift")))
    commit_date = subprocess.check_output(["git", "log", "-1", "--format=%ct"], text=True).strip()
    container = "iCloud." + app
    group = team + "." + app + ".shared"
    products = []
    targets = []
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
            phases.append(phase("PBXCopyFilesBuildPhase", [products[0]], dstPath="", dstSubfolderSpec="13",
                                name="Embed App Extensions"))
        products.append(obj("PBXFileReference", path=name+(".appex" if widget else ".app"),
                            explicitFileType="wrapper.app-extension" if widget else "wrapper.application",
                            sourceTree="BUILT_PRODUCTS_DIR"))
        targets.append(obj("PBXNativeTarget", name=name, productName=name, productReference=products[-1],
                           productType="com.apple.product-type." + ("app-extension" if widget else "application"),
                           buildConfigurationList=configs(**settings), buildPhases=phases, buildRules=[], dependencies=dependencies))
    group_id = obj("PBXGroup", children=list(files.values()) + products, sourceTree="<group>")
    cfg = configs(ALWAYS_SEARCH_USER_PATHS="NO", SDKROOT="iphoneos", SUPPORTED_PLATFORMS="iphoneos",
                  IPHONEOS_DEPLOYMENT_TARGET="17.0", TARGETED_DEVICE_FAMILY="1,2",
                  SWIFT_VERSION="5.0", SWIFT_OPTIMIZATION_LEVEL="-O", DEBUG_INFORMATION_FORMAT="dwarf-with-dsym",
                  CODE_SIGN_STYLE="Automatic", DEVELOPMENT_TEAM=team, SUPPORTS_MACCATALYST="NO")
    root = obj("PBXProject", mainGroup=group_id, targets=targets, buildConfigurationList=cfg, projectDirPath="",
               projectRoot="", compatibilityVersion="Xcode 14.0", developmentRegion="en", knownRegions=["en","ja","zh-Hant"])
    (project/"project.pbxproj").write_text(json.dumps(dict(archiveVersion="1", objectVersion="56", classes={},
                                                          objects=objects, rootObject=root), indent=2))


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
    for bundle in (main, widget):
        info = plist(bundle/"Info.plist")
        ident = app if bundle == main else app+".widgets"
        expected = dict(UIDeviceFamily=[1, 2], CFBundleIdentifier=ident, CFBundleVersion=number, DeskdashCommit=revision,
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
        require(plist(bundle/"PrivacyInfo.xcprivacy") == plist(Path("Phone/PrivacyInfo.xcprivacy")), "privacy manifest")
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
    print(f"Verified {meta['CFBundleShortVersionString']} ({number}) · {revision} · {app} + widgets")


if __name__ == "__main__":
    action, directory, *args = sys.argv[1:]
    if action == "generate":
        generate(Path(directory), *args[:4], args[4:])
    elif action in ("check", "signed"):
        verify(Path(directory), *args, signed=action == "signed")
    else:
        sys.exit("Unknown archive action")
