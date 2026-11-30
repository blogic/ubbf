'use strict';

// Included with { schemas } as the scope by module_api_build() in
// datamodel.uc and by schema-gen.uc; there is nothing to export from an
// included file, so each definition is added to that object.
//
// TR-181 has no parameter for the captive network, the kind of
// authentication, the RADIUS servers or the clients, so these are X_UBBF
// extensions.

schemas.CaptivePortal = {
    path: 'Device.CaptivePortal.',
    schema: {
        'Enable': dm_type.BOOL | dm_type.WRITABLE,
        'Status': dm_type.STRING,
        'AllowedList': dm_type.STRING | dm_type.WRITABLE,
        'URL': dm_type.STRING | dm_type.WRITABLE,
        'X_UBBF_Interface': dm_type.STRING | dm_type.WRITABLE,
        'X_UBBF_AuthMode': dm_type.STRING | dm_type.WRITABLE,
        'X_UBBF_IdleTimeout': dm_type.UINT | dm_type.WRITABLE,
        'X_UBBF_SessionTimeout': dm_type.UINT | dm_type.WRITABLE,
        'X_UBBF_ClientNumberOfEntries': dm_type.UINT
    },
    defaults: {
        'Enable': 'false',
        'Status': 'Disabled',
        'AllowedList': '',
        'URL': '',
        'X_UBBF_Interface': '',
        'X_UBBF_AuthMode': 'ClickToContinue',
        'X_UBBF_IdleTimeout': '600',
        'X_UBBF_SessionTimeout': '0',
        'X_UBBF_ClientNumberOfEntries': '0'
    },
    constraints: {
        'Status': { enum: [ 'Disabled', 'Enabled', 'Error_URLEmpty', 'Error' ] },
        'AllowedList': { list: true },
        'URL': { max_length: 2048 },
        'X_UBBF_Interface': { max_length: 256 },
        'X_UBBF_AuthMode': { enum: [ 'ClickToContinue', 'RADIUS', 'UAM' ] }
    }
};

schemas.CaptivePortal_UAM = {
    path: 'Device.CaptivePortal.X_UBBF_UAM.',
    schema: {
        'Port': dm_type.UINT | dm_type.WRITABLE,
        'Secret': dm_type.STRING | dm_type.WRITABLE
    },
    defaults: {
        'Port': '3990',
        'Secret': ''
    },
    constraints: {
        'Port': { min: 1, max: 65535 },
        'Secret': { secured: true, max_length: 64 }
    }
};

schemas.CaptivePortal_RADIUS = {
    path: 'Device.CaptivePortal.X_UBBF_RADIUS.',
    schema: {
        'ServerAddress': dm_type.STRING | dm_type.WRITABLE,
        'ServerPort': dm_type.UINT | dm_type.WRITABLE,
        'Secret': dm_type.STRING | dm_type.WRITABLE,
        'AccountingServerAddress': dm_type.STRING | dm_type.WRITABLE,
        'AccountingServerPort': dm_type.UINT | dm_type.WRITABLE,
        'AccountingSecret': dm_type.STRING | dm_type.WRITABLE,
        'NASIdentifier': dm_type.STRING | dm_type.WRITABLE
    },
    defaults: {
        'ServerAddress': '',
        'ServerPort': '1812',
        'Secret': '',
        'AccountingServerAddress': '',
        'AccountingServerPort': '1813',
        'AccountingSecret': '',
        'NASIdentifier': ''
    },
    constraints: {
        'ServerAddress': { max_length: 256 },
        'ServerPort': { min: 1, max: 65535 },
        'Secret': { secured: true, max_length: 64 },
        'AccountingServerAddress': { max_length: 256 },
        'AccountingServerPort': { min: 1, max: 65535 },
        'AccountingSecret': { secured: true, max_length: 64 },
        'NASIdentifier': { max_length: 64 }
    }
};

schemas.CaptivePortal_Client = {
    path: 'Device.CaptivePortal.X_UBBF_Client.{i}.',
    schema: {
        'MACAddress': dm_type.STRING,
        'IPAddress': dm_type.STRING,
        'UserName': dm_type.STRING,
        'SessionID': dm_type.STRING,
        'Duration': dm_type.UINT,
        'SecondsRemaining': dm_type.UINT,
        'Disconnect()': { type: 'sync', input: [] }
    },
    defaults: {
        'MACAddress': '',
        'IPAddress': '',
        'UserName': '',
        'SessionID': '',
        'Duration': '0',
        'SecondsRemaining': '0'
    },
    addable: false
};
