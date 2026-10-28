function render_config() {
/**
 * Generates UCI DNS relay redirect entries from Device.DNS.Relay.
 *
 * @returns {string} UCI batch output for DNS redirects and allow rules
 */
function generate_dns_redirects() {
	for (let iface, data in dns_relay_plan(config)) {
		let redir_name = `dns_redir_${iface}`;
		let rule_name = `dns_allow_${iface}`;

		uci_named_section(output, `firewall.${redir_name}`, 'redirect');
		uci_set_string(output, `firewall.${redir_name}.name`, `DNS-redirect-${iface}`);
		uci_set_string(output, `firewall.${redir_name}.src`, iface);
		uci_set_number(output, `firewall.${redir_name}.src_dport`, 53);
		uci_set_number(output, `firewall.${redir_name}.dest_port`, data.port);
		uci_set_string(output, `firewall.${redir_name}.proto`, 'tcp udp');
		uci_set_string(output, `firewall.${redir_name}.target`, 'DNAT');

		uci_named_section(output, `firewall.${rule_name}`, 'rule');
		uci_set_string(output, `firewall.${rule_name}.name`, `Allow-DNS-${iface}`);
		uci_set_string(output, `firewall.${rule_name}.src`, iface);
		uci_set_number(output, `firewall.${rule_name}.dest_port`, data.port);
		uci_set_string(output, `firewall.${rule_name}.proto`, 'tcp udp');
		uci_set_string(output, `firewall.${rule_name}.target`, 'ACCEPT');
	}

	return;
}

/**
 * Generates UCI port mapping redirect entries from Device.NAT.PortMapping.
 *
 * @returns {string} UCI batch output for port forwards
 */
function generate_port_mappings() {
	let instances = ubbf_instances(config, 'Device.NAT.PortMapping');

	for (let pm in instances) {
		if (!ubbf_to_bool(pm.Enable))
			continue;

		uci_section(output, 'firewall redirect');
		uci_set_string(output, 'firewall.@redirect[-1].target', 'DNAT');
		uci_set_boolean(output, 'firewall.@redirect[-1].enabled', true);

		let src_zone;
		let all_interfaces = ubbf_to_bool(pm.AllInterfaces);

		if (all_interfaces) {
			// AllInterfaces=true means "match the port regardless of which
			// WAN address it arrived at". fw4 already matches any daddr
			// when src_dip is omitted; emitting src_dip='*' instead makes
			// fw4 reject the whole redirect ("invalid value '*'") and
			// also drops the hairpin reflection rule.
			let iface_name = interface_to_name(config, pm.Interface);
			src_zone = iface_name ?? 'wan';
		} else {
			src_zone = interface_to_name(config, pm.Interface);
		}

		if (src_zone)
			uci_set_string(output, 'firewall.@redirect[-1].src', src_zone);

		let iface_settings = ubbf_instances(config, 'Device.Firewall.InterfaceSetting');
		for (let ifs in iface_settings) {
			if (!ubbf_to_bool(ifs.Enable))
				continue;
			let dest_name = interface_to_name(config, ifs.Interface);
			if (!dest_name || dest_name == src_zone)
				continue;
			let dest_iface = ubbf_get(config, ifs.Interface);
			if (dest_iface?.Upstream == 'true')
				continue;
			uci_set_string(output, 'firewall.@redirect[-1].dest', dest_name);
			break;
		}

		let proto = ubbf.protocol_to_uci(pm.Protocol) ?? 'tcp';
		uci_set_string(output, 'firewall.@redirect[-1].proto', proto);

		let src_dport = ubbf.port_range_format(pm.ExternalPort, pm.ExternalPortEndRange);
		if (src_dport)
			uci_set_string(output, 'firewall.@redirect[-1].src_dport', src_dport);

		let dest_port = ubbf_to_int(pm.InternalPort);
		if (dest_port != null && dest_port > 0)
			uci_set_number(output, 'firewall.@redirect[-1].dest_port', dest_port);

		if (pm.InternalClient && pm.InternalClient != '')
			uci_set_string(output, 'firewall.@redirect[-1].dest_ip', pm.InternalClient);

		if (pm.RemoteHost && pm.RemoteHost != '')
			uci_set_string(output, 'firewall.@redirect[-1].src_ip', pm.RemoteHost);

		if (pm.Description && pm.Description != '')
			uci_set_string(output, 'firewall.@redirect[-1].name', pm.Description);

		redirect_emit_reflection(config, output);
	}

	return;
}

/**
 * Generates fw4 nat sections with target npt from
 * Device.NAT.NPTv6.InterfaceSetting. Each IP interface has a zone of its
 * own name, so the zone selects the interface; fw4 takes its device at
 * each reload, so a row also applies to an interface that comes up later.
 */
function generate_nptv6() {
	let settings = ubbf_get(config, 'Device.NAT.NPTv6.InterfaceSetting') ?? {};

	for (let key, row in settings) {
		let check = nptv6_setting_check(config, row);
		if (check.status != 'Enabled')
			continue;

		if (index(render_state.firewall_zones ?? [], check.network) < 0) {
			log_warn('NPTv6 InterfaceSetting %s: interface %s has no firewall zone', key, check.network);
			continue;
		}

		uci_section(output, 'firewall nat');
		uci_set_string(output, 'firewall.@nat[-1].name', `NPTv6-${key}`);
		uci_set_string(output, 'firewall.@nat[-1].src', check.network);
		uci_set_string(output, 'firewall.@nat[-1].target', 'npt');
		uci_set_string(output, 'firewall.@nat[-1].src_ip', check.internal);
		uci_set_string(output, 'firewall.@nat[-1].snat_ip', check.external);
	}
}

	generate_dns_redirects();
	generate_port_mappings();
	if (dm_visible('2.21', null))
		generate_nptv6();
}
render_config();
