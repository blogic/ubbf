'use strict';

// Included with { schemas } as the scope by module_api_build() in
// datamodel.uc and by schema-gen.uc; there is nothing to export from an
// included file, so each definition is added to that object.
//
// TR-181 has no parameter for the captive network, the kind of
// authentication or the clients, so these are X_UBBF extensions.
// AllowedList is not implemented yet.

schemas.CaptivePortal = {
    path: 'Device.CaptivePortal.',
    schema: {
        'Enable': dm_type.BOOL | dm_type.WRITABLE,
        'Status': dm_type.STRING,
        // 'AllowedList': dm_type.STRING | dm_type.WRITABLE,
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
        'URL': '',
        'X_UBBF_Interface': '',
        'X_UBBF_AuthMode': 'ClickToContinue',
        'X_UBBF_IdleTimeout': '600',
        'X_UBBF_SessionTimeout': '0',
        'X_UBBF_ClientNumberOfEntries': '0'
    },
    constraints: {
        'Status': { enum: [ 'Disabled', 'Enabled', 'Error_URLEmpty', 'Error' ] },
        'URL': { max_length: 2048 },
        'X_UBBF_Interface': { max_length: 256 },
        'X_UBBF_AuthMode': { enum: [ 'ClickToContinue' ] }
    }
};

schemas.CaptivePortal_Client = {
    path: 'Device.CaptivePortal.X_UBBF_Client.{i}.',
    schema: {
        'MACAddress': dm_type.STRING,
        'IPAddress': dm_type.STRING,
        'SessionID': dm_type.STRING,
        'Duration': dm_type.UINT,
        'SecondsRemaining': dm_type.UINT,
        'Disconnect()': { type: 'sync', input: [] }
    },
    defaults: {
        'MACAddress': '',
        'IPAddress': '',
        'SessionID': '',
        'Duration': '0',
        'SecondsRemaining': '0'
    },
    addable: false
};
