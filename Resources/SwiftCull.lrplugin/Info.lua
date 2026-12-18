return {
    LrSdkVersion = 6.0,
    LrSdkMinimumVersion = 6.0,
    LrToolkitIdentifier = 'com.jorbans.swiftcull.sync',
    LrPluginName = 'SwiftCull',
    LrInitPlugin = 'Init.lua',
    LrShutdownPlugin = 'Shutdown.lua',
    LrForceInitPlugin = true,
    LrLibraryMenuItems = {
        { title = 'SwiftCull 同步状态', file = 'Status.lua' },
    },
    VERSION = { major = 1, minor = 1, revision = 0, build = 4 },
}
