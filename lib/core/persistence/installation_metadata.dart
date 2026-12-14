/// Installation state is deliberately excluded from user backups.
const installationAccessKey = 'installation-access:v1';
// Installation-only distinction between the new-install default and a choice
// made by the reader. It must not be transferred by ordinary user backups.
const appHomeDefaultKey = 'app-home-default:v1';
const freshInstallationAccess =
    '{"version":1,"introductionSeen":false,"adultVerified":false,'
    '"protectContentFilter":false,"failures":0,"retryAfter":null}';
const upgradedInstallationAccess =
    '{"version":1,"introductionSeen":true,"adultVerified":true,'
    '"protectContentFilter":false,"failures":0,"retryAfter":null}';
