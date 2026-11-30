'use strict';

// Out-of-tree module. `ubbf_module` is the scope datamodel.uc includes this
// file with, and it is visible only while the include runs, so anything the
// handlers below use later has to be bound here. See docs/ARCHITECTURE.md.

const ubbf = ubbf_module.ubbf;
const model = ubbf_module.model;
const operations = ubbf_module.operations;

const ubus = require('ubus');

const schema = ubbf_module.schema;
const schema_defaults = ubbf_module.schema_defaults;

// render.uc writes the one uspot section under this name.
const USPOT = 'captive';
const CLIENT_TABLE = 'Device.CaptivePortal.X_UBBF_Client';
const IP_INTERFACE_RE = regexp('^Device\\.IP\\.Interface\\.[0-9]+$');

const captiveportal = {};
include('./shared.uc', { captiveportal });

/**
 * Converts a uspot client to a Device.CaptivePortal.X_UBBF_Client row.
 *
 * @param {object} client - Client data of `uspot client_get`, with `mac`
 * @returns {object} Row
 */
function client_to_object(client) {
	return {
		MACAddress: client.mac,
		IPAddress: client.client_ip ?? '',
		UserName: client.username ?? '',
		SessionID: client.sessionid ?? '',
		Duration: sprintf('%d', client.duration ?? 0),
		SecondsRemaining: sprintf('%d', client.seconds_remaining ?? 0)
	};
}

/**
 * Fetches the state of the uspot instance.
 *
 * @returns {boolean|null} True while uspot serves clients, null when uspot
 *   does not answer
 */
function state_fetch() {
	let state = ubus?.call('uspot', 'state_get', { uspot: USPOT })?.[USPOT];

	return state == null ? null : !!state;
}

/**
 * Fetches the authenticated clients from uspot.
 *
 * @returns {object} Client data by MAC address, empty when uspot does not
 *   answer
 */
function clients_fetch() {
	let clients = ubus?.call('uspot', 'client_get', { uspot: USPOT }) ?? {};

	for (let mac, client in clients)
		client.mac = mac;

	return clients;
}

/**
 * Returns the authenticated clients by instance number.
 *
 * @returns {object} Client data by instance number
 */
function clients_numbered() {
	let clients = ubbf.cache_call(clients_fetch);
	let macs = sort(keys(clients));

	ubbf.instance_prune(CLIENT_TABLE, macs);

	return ubbf.instance_rows(CLIENT_TABLE, macs, (mac) => clients[mac]);
}

/**
 * Tells if the configuration lets the portal run.
 *
 * @param {object} cfg - Device.CaptivePortal with its defaults
 * @returns {boolean} True when the portal is enabled, has an interface,
 *   for RADIUS and UAM a server with its secret, and for UAM a URL
 */
function portal_configured(cfg) {
	if (!ubbf.to_bool(cfg.Enable) || !cfg.X_UBBF_Interface)
		return false;
	if (cfg.X_UBBF_AuthMode != 'RADIUS' && cfg.X_UBBF_AuthMode != 'UAM')
		return true;
	if (cfg.X_UBBF_AuthMode == 'UAM' && !cfg.URL)
		return false;

	return !!cfg.X_UBBF_RADIUS?.ServerAddress && !!cfg.X_UBBF_RADIUS?.Secret;
}

/**
 * Get handler for Device.CaptivePortal.
 *
 * @param {object} ctx - Context with the stored configuration
 * @returns {object} Configuration with the live status
 */
function portal_get(ctx) {
	let cfg = { ...schema_defaults('CaptivePortal'), ...(ctx.config ?? {}) };
	let status = 'Disabled';

	if (ubbf.to_bool(cfg.Enable) && cfg.X_UBBF_AuthMode == 'UAM' && !cfg.URL)
		status = 'Error_URLEmpty';
	else if (ubbf.to_bool(cfg.Enable))
		status = (portal_configured(cfg) && state_fetch()) ? 'Enabled' : 'Error';

	return { ...cfg, Status: status };
}

/**
 * Checks a value of AllowedList. A host name is refused: the firewall set
 * of the list holds addresses, and no resolver fills it.
 *
 * @param {string} value - Comma-separated list
 * @returns {number} 0 to accept, a negative value to refuse
 */
function allowed_list_check(value) {
	for (let item in ubbf.csv_to_list(value ?? '')) {
		if (captiveportal.allowed_family(item))
			continue;

		ubbf.log_err('CaptivePortal: AllowedList item %s is no IP address or prefix', item);
		return -1;
	}

	return 0;
}

/**
 * Set handler for Device.CaptivePortal.
 *
 * @param {object} ctx - Context with the parameter and its new value
 * @returns {number} 0 to accept, a negative value to refuse
 */
function portal_set(ctx) {
	if (ctx.param == 'AllowedList')
		return allowed_list_check(ctx.value);
	if (ctx.param != 'X_UBBF_Interface' || ctx.value == '')
		return 0;

	if (!match(ctx.value, IP_INTERFACE_RE)) {
		ubbf.log_err('CaptivePortal: X_UBBF_Interface must be a Device.IP.Interface row, got %s', ctx.value);
		return -1;
	}

	return 0;
}

/**
 * Firewall hook of Device.CaptivePortal: opens the port of the portal page
 * on the captive interface, and for UAM the port of the logon requests.
 *
 * @param {object} inst - Stored Device.CaptivePortal, empty when absent
 * @param {object} root - Configuration tree
 * @param {string} path - Path of the object
 * @returns {array|null} Service descriptors
 */
function portal_firewall(inst, root, path) {
	let cfg = { ...schema_defaults('CaptivePortal'), ...(inst ?? {}) };

	if (!portal_configured(cfg))
		return null;

	let name = ubbf.interface_to_name(root, cfg.X_UBBF_Interface);
	if (!name)
		return null;

	let claims = [ {
		type: 'Service',
		alias: sprintf('cpe-captiveportal-http-%s', name),
		Interface: cfg.X_UBBF_Interface,
		Protocol: '6',
		DestPort: '80',
		Action: 'Accept'
	} ];

	if (cfg.X_UBBF_AuthMode != 'UAM')
		return claims;

	push(claims, {
		type: 'Service',
		alias: sprintf('cpe-captiveportal-uam-%s', name),
		Interface: cfg.X_UBBF_Interface,
		Protocol: '6',
		DestPort: cfg.X_UBBF_UAM?.Port ?? schema_defaults('CaptivePortal_UAM').Port,
		Action: 'Accept'
	});

	return claims;
}

/**
 * Get handler for Device.CaptivePortal.X_UBBF_Client.{i}.
 *
 * @param {object} ctx - Context with optional instance number
 * @returns {object|null} One client or all clients by instance number
 */
function client_get(ctx) {
	let clients = clients_numbered();

	if (ctx.instance == null) {
		let rows = {};

		for (let number, client in clients)
			rows[number] = client_to_object(client);

		return rows;
	}

	let client = clients[`${ctx.instance}`];

	return client ? client_to_object(client) : null;
}

/**
 * Handler of X_UBBF_Client.{i}.Disconnect(): ends the session of a client,
 * which then gets the portal page again.
 *
 * @param {object} input - Input arguments, none
 * @param {string} command_key - Command key
 * @param {array} instances - Instance numbers of the path
 * @param {object} root - Runtime tree
 * @returns {object|null} Empty output, or null when the client is unknown
 *   or uspot refuses
 */
function client_disconnect(input, command_key, instances, root) {
	let client = clients_numbered()[`${instances[0]}`];

	if (!client)
		return null;

	// client_remove answers with a status alone. ubus.error() keeps the
	// error of an earlier call until it is read, so read it first.
	ubus?.error();
	ubus?.call('uspot', 'client_remove', { uspot: USPOT, address: client.mac });
	if (ubus?.error()) {
		ubbf.log_err('CaptivePortal: uspot did not remove %s', client.mac);
		return null;
	}

	ubbf.cache_invalidate(clients_fetch);

	return {};
}

model['Device.CaptivePortal'] = {
	schema: schema('CaptivePortal'),
	get: portal_get,
	set: portal_set,
	firewall: portal_firewall
};

model['Device.CaptivePortal.X_UBBF_RADIUS'] = {
	schema: schema('CaptivePortal_RADIUS')
};

model['Device.CaptivePortal.X_UBBF_UAM'] = {
	schema: schema('CaptivePortal_UAM')
};

model['Device.CaptivePortal.X_UBBF_Client'] = {
};

model['Device.CaptivePortal.X_UBBF_Client.{i}'] = {
	schema: schema('CaptivePortal_Client'),
	get: client_get,
	addable: false
};

operations['Device.CaptivePortal.X_UBBF_Client.{i}.Disconnect()'] = {
	type: 'sync',
	handler: client_disconnect
};
