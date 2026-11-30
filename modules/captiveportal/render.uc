const IP_INTERFACE_RE = regexp('^Device\\.IP\\.Interface\\.[0-9]+$');

// The uspot section and the fw4 set of authenticated clients, which
// handler.uc and the uwsd backend name as well.
const USPOT = 'captive';
const CLIENT_SET = 'uspot';

const captiveportal = {};
include('./shared.uc', { captiveportal });

const AUTH_MODES = {
	ClickToContinue: 'click-to-continue',
	RADIUS: 'radius',
	UAM: 'uam'
};

/**
 * Returns the identity of the device as a NAS: the serial number with its
 * OUI, which make up the MAC address of the WAN port.
 *
 * @returns {object} `{ id, mac }`, `mac` as AA-BB-CC-DD-EE-FF
 */
function nas_identity() {
	let info = deviceinfo_get();
	let hex = `${info?.ManufacturerOUI ?? ''}${info?.SerialNumber ?? ''}`;
	let m = match(hex, /^([0-9A-F]{2})([0-9A-F]{2})([0-9A-F]{2})([0-9A-F]{2})([0-9A-F]{2})([0-9A-F]{2})$/);

	return { id: hex, mac: m ? join('-', slice(m, 1)) : '00-00-00-00-00-00' };
}

/**
 * Tells if the mode of the portal asks a RADIUS server.
 *
 * @param {object} portal - Device.CaptivePortal config
 * @returns {boolean} True for RADIUS and UAM
 */
function radius_mode(portal) {
	return portal.X_UBBF_AuthMode == 'RADIUS' || portal.X_UBBF_AuthMode == 'UAM';
}

/**
 * Tells if the RADIUS settings let uspot start: without a server and its
 * secret uspot refuses its whole configuration.
 *
 * UAM needs the URL of the login server as well.
 *
 * @param {object} portal - Device.CaptivePortal config
 * @returns {boolean} True for click-to-continue, or with what RADIUS or
 *   UAM needs
 */
function radius_usable(portal) {
	if (!radius_mode(portal))
		return true;
	if (portal.X_UBBF_AuthMode == 'UAM' && !portal.URL)
		return false;

	return !!portal.X_UBBF_RADIUS?.ServerAddress && !!portal.X_UBBF_RADIUS?.Secret;
}

/**
 * Writes the UAM options of the uspot section.
 *
 * @param {string} section - UCI path of the uspot section
 * @param {object} portal - Device.CaptivePortal config
 */
function uam_render(section, portal) {
	uci_set_string(output, `${section}.uam_server`, portal.URL);
	uci_set_number(output, `${section}.uam_port`, ubbf_to_int(portal.X_UBBF_UAM?.Port) ?? 3990);
	// The challenge of a client is the MD5 of this value and its MAC
	// address. It is no secret: the login server gets it in the URL.
	uci_set_string(output, `${section}.challenge`, nas_identity().id);

	if (portal.X_UBBF_UAM?.Secret)
		uci_set_secret(output, `${section}.uam_secret`, portal.X_UBBF_UAM.Secret);
}

/**
 * Writes the RADIUS options of the uspot section.
 *
 * @param {string} section - UCI path of the uspot section
 * @param {object} radius - Device.CaptivePortal.X_UBBF_RADIUS config
 */
function radius_render(section, radius) {
	let nas = nas_identity();

	uci_set_string(output, `${section}.auth_server`, radius.ServerAddress);
	uci_set_number(output, `${section}.auth_port`, ubbf_to_int(radius.ServerPort) ?? 1812);
	uci_set_secret(output, `${section}.auth_secret`, radius.Secret);
	uci_set_string(output, `${section}.nasid`, radius.NASIdentifier ? radius.NASIdentifier : nas.id);
	uci_set_string(output, `${section}.nasmac`, nas.mac);

	if (!radius.AccountingServerAddress || !radius.AccountingSecret)
		return;

	uci_set_string(output, `${section}.acct_server`, radius.AccountingServerAddress);
	uci_set_number(output, `${section}.acct_port`, ubbf_to_int(radius.AccountingServerPort) ?? 1813);
	uci_set_secret(output, `${section}.acct_secret`, radius.AccountingSecret);
}

/**
 * Returns the netifd name of the captive network.
 *
 * @param {object} portal - Device.CaptivePortal config
 * @returns {string|null} Name, or null when the portal cannot run
 */
function captive_network(portal) {
	if (!ubbf_to_bool(portal?.Enable))
		return null;
	if (!match(portal.X_UBBF_Interface ?? '', IP_INTERFACE_RE))
		return null;
	if (!ubbf_to_bool(ubbf_get(config, portal.X_UBBF_Interface)?.Enable))
		return null;

	return interface_to_name(config, portal.X_UBBF_Interface);
}

/**
 * Writes the fw4 set and rule for the AllowedList items of one address
 * family: each client reaches these destinations without a session.
 *
 * @param {string} zone - fw4 zone of the captive network
 * @param {number} family - 4 or 6
 * @param {array} items - IP addresses and prefixes of that family
 */
function allowed_render(zone, family, items) {
	if (!length(items))
		return;

	let name = `${CLIENT_SET}_allow${family}`;

	uci_named_section(output, `firewall.${name}`, 'ipset');
	uci_set_string(output, `firewall.${name}.name`, name);
	uci_set_string(output, `firewall.${name}.family`, `ipv${family}`);
	uci_list_string(output, `firewall.${name}.match`, 'dest_net');
	for (let item in items)
		uci_list_string(output, `firewall.${name}.entry`, item);

	uci_section(output, 'firewall rule');
	uci_set_string(output, 'firewall.@rule[-1].name', `CaptivePortal-AllowedList-IPv${family}`);
	uci_set_string(output, 'firewall.@rule[-1].src', zone);
	uci_set_string(output, 'firewall.@rule[-1].dest', '*');
	uci_set_string(output, 'firewall.@rule[-1].proto', 'all');
	uci_set_string(output, 'firewall.@rule[-1].family', `ipv${family}`);
	uci_set_string(output, 'firewall.@rule[-1].ipset', name);
	uci_set_string(output, 'firewall.@rule[-1].target', 'ACCEPT');
}

/**
 * Writes the fw4 sections of the portal. A client is authenticated while
 * its MAC address is in the set, which uspotfilter maintains.
 *
 * @param {string} zone - fw4 zone of the captive network
 * @param {array} allowed - AllowedList items
 */
function firewall_render(zone, allowed) {
	uci_named_section(output, `firewall.${CLIENT_SET}`, 'ipset');
	uci_set_string(output, `firewall.${CLIENT_SET}.name`, CLIENT_SET);
	uci_list_string(output, `firewall.${CLIENT_SET}.match`, 'src_mac');

	uci_section(output, 'firewall redirect');
	uci_set_string(output, 'firewall.@redirect[-1].name', 'CaptivePortal-Redirect');
	uci_set_string(output, 'firewall.@redirect[-1].src', zone);
	uci_set_string(output, 'firewall.@redirect[-1].src_dport', '80');
	uci_set_string(output, 'firewall.@redirect[-1].proto', 'tcp');
	uci_set_string(output, 'firewall.@redirect[-1].target', 'DNAT');
	uci_set_boolean(output, 'firewall.@redirect[-1].reflection', false);
	uci_set_string(output, 'firewall.@redirect[-1].ipset', `!${CLIENT_SET}`);

	for (let family in [ 4, 6 ])
		allowed_render(zone, family, filter(allowed, (item) => captiveportal.allowed_family(item) == family));

	// fw4 evaluates every rule before the zone forwardings, so this rule
	// holds a client back whatever the forwardings of the zone allow.
	uci_section(output, 'firewall rule');
	uci_set_string(output, 'firewall.@rule[-1].name', 'CaptivePortal-Reject-Unauthenticated');
	uci_set_string(output, 'firewall.@rule[-1].src', zone);
	uci_set_string(output, 'firewall.@rule[-1].dest', '*');
	uci_set_string(output, 'firewall.@rule[-1].proto', 'all');
	uci_set_string(output, 'firewall.@rule[-1].ipset', `!${CLIENT_SET}`);
	uci_set_string(output, 'firewall.@rule[-1].target', 'REJECT');
}

function render_config() {
	let portal = ubbf_get(config, 'Device.CaptivePortal');
	let network = captive_network(portal);
	let enabled = !!network && radius_usable(portal);

	services.set_enabled('uspotfilter', enabled);
	services.set_enabled('uspot', enabled);
	services.set_enabled('ubbf-captiveportal', enabled);

	if (!enabled)
		return;

	let section = `uspot.${USPOT}`;

	uci_named_section(output, section, 'uspot');
	uci_set_string(output, `${section}.auth_mode`, AUTH_MODES[portal.X_UBBF_AuthMode] ?? AUTH_MODES.ClickToContinue);
	uci_set_string(output, `${section}.interface`, network);
	uci_set_string(output, `${section}.setname`, CLIENT_SET);
	uci_set_number(output, `${section}.idle_timeout`, ubbf_to_int(portal.X_UBBF_IdleTimeout) ?? 600);
	uci_set_number(output, `${section}.session_timeout`, ubbf_to_int(portal.X_UBBF_SessionTimeout) ?? 0);

	if (radius_mode(portal))
		radius_render(section, portal.X_UBBF_RADIUS);
	if (portal.X_UBBF_AuthMode == 'UAM')
		uam_render(section, portal);

	firewall_render(network, csv_to_list(portal.AllowedList ?? ''));
}
uci_comment(output, '# generated by captiveportal/render.uc');
render_config();
