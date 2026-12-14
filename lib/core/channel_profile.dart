/// The default build only ships the green assets. The full build stages
/// additional, separately filtered files for the duration of the build.
const fullChannels = bool.fromEnvironment('ZERO_FULL_CHANNELS');
const channelProfile = fullChannels ? 'full' : 'green';
const channelAsset = 'assets/channels/$channelProfile';
