#!/usr/bin/env python3
"""编译后、codesign 之前，把完整 Info.plist 写回浮词提词器主 App 产物。

单 target 独立 App（无键盘 / 无 Widget 扩展）。
为什么必须这么做：
  Xcode 构建期可能就地改写仓库里的 Info.plist，且 GENERATE_INFOPLIST_FILE=NO
  时生成的 plist 会缺字段。本脚本不依赖源文件，直接内置必需字段，
  再继承构建元数据，保证产物含：
    BundleID / PackageType / 后台模式(audio) / 麦克风 / 语音识别 / 图标三键 / 方向。
必须在 codesign 之前执行，否则 _CodeSignature/CodeResources 哈希对不上。
"""
import plistlib
import sys
from pathlib import Path

APP_ID = "app.mulberry6323.twilight7904"
APP_NAME = "浮词"
EXEC = "Teleprompter"

BUILD_META_KEYS = (
    "MinimumOSVersion", "DTPlatformName", "DTPlatformVersion",
    "DTPlatformBuild", "DTSDKName", "DTSDKBuild", "DTXcode",
    "DTXcodeBuild", "DTCompiler", "BuildMachineOSBuild",
    "CFBundleSupportedPlatforms", "UIDeviceFamily", "CFBundleInfoDictionaryVersion",
)

ORIENTATIONS = [
    "UIInterfaceOrientationPortrait",
    "UIInterfaceOrientationPortraitUpsideDown",
    "UIInterfaceOrientationLandscapeLeft",
    "UIInterfaceOrientationLandscapeRight",
]

MAIN_APP_PLIST = {
    "CFBundleDevelopmentRegion": "zh-Hans",
    "CFBundleDisplayName": APP_NAME,
    "CFBundleIdentifier": APP_ID,
    "CFBundleExecutable": EXEC,
    "CFBundleInfoDictionaryVersion": "6.0",
    "CFBundleName": APP_NAME,
    "CFBundlePackageType": "APPL",
    "CFBundleSignature": "????",
    "CFBundleShortVersionString": "1.0.0",
    "CFBundleVersion": "1",
    "LSRequiresIPhoneOS": True,
    "MinimumOSVersion": "17.0",
    "UILaunchScreen": {"UIColorName": "LaunchBackground"},
    "UISupportedInterfaceOrientations": ORIENTATIONS,
    "UISupportedInterfaceOrientations~ipad": ORIENTATIONS,
    "UIBackgroundModes": ["audio"],
    "NSMicrophoneUsageDescription": "语音跟读需要麦克风，仅在本机识别朗读进度，不录音、不上传。",
    "NSSpeechRecognitionUsageDescription": "用于语音跟读，在本机识别你读到的位置，不联网、不保存文稿。",
    "CFBundleIconName": "AppIcon",
    "CFBundleIcons": {
        "CFBundlePrimaryIcon": {
            "CFBundleIconName": "AppIcon",
        },
    },
    "CFBundleIcons~ipad": {
        "CFBundlePrimaryIcon": {
            "CFBundleIconName": "AppIcon",
        },
    },
    "UIRequiredDeviceCapabilities": ["arm64"],
}


def patch(prod_path, required):
    generated = plistlib.loads(Path(prod_path).read_bytes())
    print("[诊断] 原有顶层键: %s" % sorted(generated.keys()))
    result = dict(required)
    for key in BUILD_META_KEYS:
        if key in generated and key not in result:
            result[key] = generated[key]
    Path(prod_path).write_bytes(plistlib.dumps(result, fmt=plistlib.FMT_XML,
                                               sort_keys=True))
    return result


def verify(data):
    print("[主 app] CFBundleIdentifier = %s" % data.get("CFBundleIdentifier"))
    print("[主 app] CFBundleExecutable = %s" % data.get("CFBundleExecutable"))
    print("[主 app] CFBundlePackageType= %s" % data.get("CFBundlePackageType"))
    print("[主 app] CFBundleDisplayName= %s" % data.get("CFBundleDisplayName"))
    print("[主 app] UIBackgroundModes = %s" % data.get("UIBackgroundModes"))
    print("[主 app] CFBundleIconName  = %s" % data.get("CFBundleIconName"))
    ok = True
    if data.get("CFBundleIdentifier") != APP_ID or data.get("CFBundlePackageType") != "APPL":
        print("[FATAL] BundleID / 包类型不对")
        ok = False
    if not data.get("CFBundleExecutable"):
        print("[FATAL] 缺 CFBundleExecutable")
        ok = False
    if data.get("UIBackgroundModes") != ["audio"]:
        print("[FATAL] 缺画中画后台模式 audio")
        ok = False
    if not data.get("NSMicrophoneUsageDescription"):
        print("[FATAL] 缺麦克风说明")
        ok = False
    if not data.get("NSSpeechRecognitionUsageDescription"):
        print("[FATAL] 缺语音识别说明")
        ok = False
    if data.get("CFBundleIconName") != "AppIcon":
        print("[警告] 缺图标声明，桌面会显示白图标")
    return ok


def main():
    app = Path("build/Build/Products/Release-iphoneos/Teleprompter.app")
    app_plist = app / "Info.plist"
    if not app_plist.exists():
        print("[FATAL] 找不到 %s，先确认 xcodebuild 产物名是 Teleprompter.app" % app_plist)
        sys.exit(1)

    main_app = patch(app_plist, MAIN_APP_PLIST)
    (app / "PkgInfo").write_bytes(b"APPL????")

    if not verify(main_app):
        sys.exit("[FATAL] Info.plist 关键字段校验失败，终止构建")
    print("[OK] 浮词 Info.plist 已修正并通过自检（单 target，无扩展）")


if __name__ == "__main__":
    main()
