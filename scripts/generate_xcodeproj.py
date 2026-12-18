#!/usr/bin/env python3
"""Generates a valid Xcode 15/16 project.pbxproj and shared TeleportationCam.xcscheme."""
import hashlib
import pathlib

IOS_ROOT = pathlib.Path(__file__).resolve().parents[1]
PBX_DIR = IOS_ROOT / "TeleportationCam.xcodeproj"
SCHEME_DIR = PBX_DIR / "xcshareddata" / "xcschemes"


def uid(tag: str) -> str:
    return hashlib.sha1(tag.encode("utf-8")).hexdigest()[:24].upper()


def collect_sources(rel_dir: str):
    base = IOS_ROOT / rel_dir
    files = sorted(
        p.relative_to(IOS_ROOT).as_posix()
        for p in base.rglob("*")
        if p.is_file() and p.suffix in (".swift", ".metal")
    )
    return files


def main():
    app_sources = collect_sources("TeleportationCam")
    test_sources = collect_sources("TeleportationCamTests")
    ui_test_sources = collect_sources("TeleportationCamUITests")
    assets_rel = "TeleportationCam/Resources/Assets.xcassets"
    info_plist_rel = "TeleportationCam/Resources/Info.plist"

    debug_cfg = "Configuration/Debug.xcconfig"
    release_cfg = "Configuration/Release.xcconfig"

    frameworks = [
        "AVFoundation", "Vision", "ARKit", "CoreMotion",
        "Metal", "MetalKit", "CoreImage", "Accelerate", "Photos", "AudioToolbox"
    ]

    pbx_file_refs = []
    pbx_build_files = []
    app_source_build_ids = []
    test_source_build_ids = []
    ui_test_source_build_ids = []
    app_resource_build_ids = []
    framework_build_ids = []

    def add_file_ref(rel_path: str, file_type: str, source_tree: str = "SOURCE_ROOT"):
        fid = uid(f"fileref:{rel_path}")
        name = pathlib.Path(rel_path).name
        pbx_file_refs.append(
            f'\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {file_type}; name = "{name}"; path = "{rel_path}"; sourceTree = {source_tree}; }};'
        )
        return fid

    def add_build_file(file_ref_id: str, label: str, tag_prefix: str):
        bid = uid(f"buildfile:{tag_prefix}:{label}")
        pbx_build_files.append(
            f'\t\t{bid} /* {label} */ = {{isa = PBXBuildFile; fileRef = {file_ref_id} /* {label} */; }};'
        )
        return bid

    # Products
    app_product_id = uid("product:TeleportationCam.app")
    test_product_id = uid("product:TeleportationCamTests.xctest")
    ui_test_product_id = uid("product:TeleportationCamUITests.xctest")
    pbx_file_refs.append(f'\t\t{app_product_id} /* TeleportationCam.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = TeleportationCam.app; sourceTree = BUILT_PRODUCTS_DIR; }};')
    pbx_file_refs.append(f'\t\t{test_product_id} /* TeleportationCamTests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = TeleportationCamTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};')
    pbx_file_refs.append(f'\t\t{ui_test_product_id} /* TeleportationCamUITests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = TeleportationCamUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};')

    # xcconfig & Info.plist
    debug_cfg_id = add_file_ref(debug_cfg, "text.xcconfig")
    release_cfg_id = add_file_ref(release_cfg, "text.xcconfig")
    add_file_ref(info_plist_rel, "text.plist.xml")

    # Assets
    assets_id = add_file_ref(assets_rel, "folder.assetcatalog")
    app_resource_build_ids.append((add_build_file(assets_id, "Assets.xcassets", "app"), "Assets.xcassets"))

    app_file_ids = []
    for rel in app_sources:
        ftype = "sourcecode.metal" if rel.endswith(".metal") else "sourcecode.swift"
        fid = add_file_ref(rel, ftype)
        app_file_ids.append((fid, pathlib.Path(rel).name))
        app_source_build_ids.append((add_build_file(fid, pathlib.Path(rel).name, "app"), pathlib.Path(rel).name))

    test_file_ids = []
    for rel in test_sources:
        fid = add_file_ref(rel, "sourcecode.swift")
        test_file_ids.append((fid, pathlib.Path(rel).name))
        test_source_build_ids.append((add_build_file(fid, pathlib.Path(rel).name, "tests"), pathlib.Path(rel).name))

    ui_test_file_ids = []
    for rel in ui_test_sources:
        fid = add_file_ref(rel, "sourcecode.swift")
        ui_test_file_ids.append((fid, pathlib.Path(rel).name))
        ui_test_source_build_ids.append((add_build_file(fid, pathlib.Path(rel).name, "uitests"), pathlib.Path(rel).name))

    fw_file_ids = []
    for fw in frameworks:
        fid = uid(f"framework:{fw}")
        pbx_file_refs.append(
            f'\t\t{fid} /* {fw}.framework */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = "{fw}.framework"; path = "System/Library/Frameworks/{fw}.framework"; sourceTree = SDKROOT; }};'
        )
        fw_file_ids.append((fid, f"{fw}.framework"))
        framework_build_ids.append((add_build_file(fid, f"{fw}.framework", "fw"), f"{fw}.framework"))

    # Groups
    main_group_id = uid("group:main")
    app_group_id = uid("group:TeleportationCam")
    tests_group_id = uid("group:TeleportationCamTests")
    ui_tests_group_id = uid("group:TeleportationCamUITests")
    config_group_id = uid("group:Configuration")
    frameworks_group_id = uid("group:Frameworks")
    products_group_id = uid("group:Products")

    # Targets & Phases
    app_target_id = uid("target:TeleportationCam")
    test_target_id = uid("target:TeleportationCamTests")
    ui_test_target_id = uid("target:TeleportationCamUITests")
    project_id = uid("project:TeleportationCam")

    app_sources_phase = uid("phase:app:sources")
    app_frameworks_phase = uid("phase:app:frameworks")
    app_resources_phase = uid("phase:app:resources")
    test_sources_phase = uid("phase:tests:sources")
    ui_test_sources_phase = uid("phase:uitests:sources")

    test_dep_id = uid("dep:tests->app")
    ui_test_dep_id = uid("dep:uitests->app")
    test_proxy_id = uid("proxy:tests->app")
    ui_test_proxy_id = uid("proxy:uitests->app")

    proj_cfg_list = uid("cfglist:project")
    app_cfg_list = uid("cfglist:app")
    test_cfg_list = uid("cfglist:tests")
    ui_test_cfg_list = uid("cfglist:uitests")

    proj_debug_cfg = uid("cfg:project:Debug")
    proj_release_cfg = uid("cfg:project:Release")
    app_debug_cfg = uid("cfg:app:Debug")
    app_release_cfg = uid("cfg:app:Release")
    test_debug_cfg = uid("cfg:tests:Debug")
    test_release_cfg = uid("cfg:tests:Release")
    ui_test_debug_cfg = uid("cfg:uitests:Debug")
    ui_test_release_cfg = uid("cfg:uitests:Release")

    def format_children(items):
        return "\n".join(f'\t\t\t\t{i} /* {n} */,' for i, n in items)

    pbxproj = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 56;
\tobjects = {{

/* Begin PBXBuildFile section */
{chr(10).join(pbx_build_files)}
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
\t\t{test_proxy_id} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {project_id} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {app_target_id};
\t\t\tremoteInfo = TeleportationCam;
\t\t}};
\t\t{ui_test_proxy_id} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {project_id} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {app_target_id};
\t\t\tremoteInfo = TeleportationCam;
\t\t}};
/* End PBXContainerItemProxy section */

/* Begin PBXFileReference section */
{chr(10).join(pbx_file_refs)}
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{app_frameworks_phase} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{format_children(framework_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{main_group_id} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{app_group_id} /* TeleportationCam */,
\t\t\t\t{tests_group_id} /* TeleportationCamTests */,
\t\t\t\t{ui_tests_group_id} /* TeleportationCamUITests */,
\t\t\t\t{config_group_id} /* Configuration */,
\t\t\t\t{frameworks_group_id} /* Frameworks */,
\t\t\t\t{products_group_id} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{app_group_id} /* TeleportationCam */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{assets_id} /* Assets.xcassets */,
\t\t\t\t{uid("fileref:" + info_plist_rel)} /* Info.plist */,
{format_children(app_file_ids)}
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{tests_group_id} /* TeleportationCamTests */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{format_children(test_file_ids)}
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{ui_tests_group_id} /* TeleportationCamUITests */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{format_children(ui_test_file_ids)}
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{config_group_id} /* Configuration */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{debug_cfg_id} /* Debug.xcconfig */,
\t\t\t\t{release_cfg_id} /* Release.xcconfig */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{frameworks_group_id} /* Frameworks */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{format_children(fw_file_ids)}
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{products_group_id} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{app_product_id} /* TeleportationCam.app */,
\t\t\t\t{test_product_id} /* TeleportationCamTests.xctest */,
\t\t\t\t{ui_test_product_id} /* TeleportationCamUITests.xctest */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{app_target_id} /* TeleportationCam */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {app_cfg_list} /* Build configuration list for PBXNativeTarget "TeleportationCam" */;
\t\t\tbuildPhases = (
\t\t\t\t{app_sources_phase} /* Sources */,
\t\t\t\t{app_frameworks_phase} /* Frameworks */,
\t\t\t\t{app_resources_phase} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = TeleportationCam;
\t\t\tproductName = TeleportationCam;
\t\t\tproductReference = {app_product_id} /* TeleportationCam.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t{test_target_id} /* TeleportationCamTests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {test_cfg_list} /* Build configuration list for PBXNativeTarget "TeleportationCamTests" */;
\t\t\tbuildPhases = (
\t\t\t\t{test_sources_phase} /* Sources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{test_dep_id} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = TeleportationCamTests;
\t\t\tproductName = TeleportationCamTests;
\t\t\tproductReference = {test_product_id} /* TeleportationCamTests.xctest */;
\t\t\tproductType = "com.apple.product-type.bundle.unit-test";
\t\t}};
\t\t{ui_test_target_id} /* TeleportationCamUITests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {ui_test_cfg_list} /* Build configuration list for PBXNativeTarget "TeleportationCamUITests" */;
\t\t\tbuildPhases = (
\t\t\t\t{ui_test_sources_phase} /* Sources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{ui_test_dep_id} /* PBXTargetDependency */,
\t\t\t);
\t\t\tname = TeleportationCamUITests;
\t\t\tproductName = TeleportationCamUITests;
\t\t\tproductReference = {ui_test_product_id} /* TeleportationCamUITests.xctest */;
\t\t\tproductType = "com.apple.product-type.bundle.ui-testing";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{project_id} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 1600;
\t\t\t\tLastUpgradeCheck = 1600;
\t\t\t}};
\t\t\tbuildConfigurationList = {proj_cfg_list} /* Build configuration list for PBXProject "TeleportationCam" */;
\t\t\tcompatibilityVersion = "Xcode 15.0";
\t\t\tdevelopmentRegion = vi;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\tvi,
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t);
\t\t\tmainGroup = {main_group_id};
\t\t\tproductRefGroup = {products_group_id} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{app_target_id} /* TeleportationCam */,
\t\t\t\t{test_target_id} /* TeleportationCamTests */,
\t\t\t\t{ui_test_target_id} /* TeleportationCamUITests */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t{app_resources_phase} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{format_children(app_resource_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t{app_sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{format_children(app_source_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{test_sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{format_children(test_source_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t{ui_test_sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{format_children(ui_test_source_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
\t\t{test_dep_id} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {app_target_id} /* TeleportationCam */;
\t\t\ttargetProxy = {test_proxy_id} /* PBXContainerItemProxy */;
\t\t}};
\t\t{ui_test_dep_id} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {app_target_id} /* TeleportationCam */;
\t\t\ttargetProxy = {ui_test_proxy_id} /* PBXContainerItemProxy */;
\t\t}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
\t\t{proj_debug_cfg} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{proj_release_cfg} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{app_debug_cfg} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {debug_cfg_id} /* Debug.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tINFOPLIST_FILE = "{info_plist_rel}";
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.vandung.teleportationcam;
\t\t\t\tPRODUCT_NAME = TeleportationCam;
\t\t\t\tTARGETED_DEVICE_FAMILY = 1;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{app_release_cfg} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {release_cfg_id} /* Release.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tINFOPLIST_FILE = "{info_plist_rel}";
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.vandung.teleportationcam;
\t\t\t\tPRODUCT_NAME = TeleportationCam;
\t\t\t\tTARGETED_DEVICE_FAMILY = 1;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{test_debug_cfg} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tBUNDLE_LOADER = "$(TEST_HOST)";
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.vandung.teleportationcam.tests;
\t\t\t\tTEST_HOST = "$(BUILT_PRODUCTS_DIR)/TeleportationCam.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/TeleportationCam";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{test_release_cfg} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tBUNDLE_LOADER = "$(TEST_HOST)";
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.vandung.teleportationcam.tests;
\t\t\t\tTEST_HOST = "$(BUILT_PRODUCTS_DIR)/TeleportationCam.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/TeleportationCam";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{ui_test_debug_cfg} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.vandung.teleportationcam.uitests;
\t\t\t\tTEST_TARGET_NAME = TeleportationCam;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{ui_test_release_cfg} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.vandung.teleportationcam.uitests;
\t\t\t\tTEST_TARGET_NAME = TeleportationCam;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{proj_cfg_list} /* Build configuration list for PBXProject "TeleportationCam" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{proj_debug_cfg} /* Debug */,
\t\t\t\t{proj_release_cfg} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{app_cfg_list} /* Build configuration list for PBXNativeTarget "TeleportationCam" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{app_debug_cfg} /* Debug */,
\t\t\t\t{app_release_cfg} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{test_cfg_list} /* Build configuration list for PBXNativeTarget "TeleportationCamTests" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{test_debug_cfg} /* Debug */,
\t\t\t\t{test_release_cfg} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{ui_test_cfg_list} /* Build configuration list for PBXNativeTarget "TeleportationCamUITests" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ui_test_debug_cfg} /* Debug */,
\t\t\t\t{ui_test_release_cfg} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
/* End XCConfigurationList section */
\t}};
\trootObject = {project_id} /* Project object */;
}}
"""
    PBX_DIR.mkdir(parents=True, exist_ok=True)
    SCHEME_DIR.mkdir(parents=True, exist_ok=True)
    (PBX_DIR / "project.pbxproj").write_text(pbxproj, encoding="utf-8", newline="\n")

    scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1600" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{app_target_id}" BuildableName = "TeleportationCam.app" BlueprintName = "TeleportationCam" ReferencedContainer = "container:TeleportationCam.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
         <TestableReference skipped = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{test_target_id}" BuildableName = "TeleportationCamTests.xctest" BlueprintName = "TeleportationCamTests" ReferencedContainer = "container:TeleportationCam.xcodeproj">
            </BuildableReference>
         </TestableReference>
         <TestableReference skipped = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{ui_test_target_id}" BuildableName = "TeleportationCamUITests.xctest" BlueprintName = "TeleportationCamUITests" ReferencedContainer = "container:TeleportationCam.xcodeproj">
            </BuildableReference>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{app_target_id}" BuildableName = "TeleportationCam.app" BlueprintName = "TeleportationCam" ReferencedContainer = "container:TeleportationCam.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{app_target_id}" BuildableName = "TeleportationCam.app" BlueprintName = "TeleportationCam" ReferencedContainer = "container:TeleportationCam.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    (SCHEME_DIR / "TeleportationCam.xcscheme").write_text(scheme, encoding="utf-8", newline="\n")
    print(f"Generated project.pbxproj ({len(app_sources)} app, {len(test_sources)} unit test, {len(ui_test_sources)} UI test files)")


if __name__ == "__main__":
    main()