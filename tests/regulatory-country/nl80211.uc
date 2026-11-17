// Stands in for nl80211 in tests/regulatory-country.uc: the wiphy dump of a
// tri-band radio whose channels follow the domain of tests/bin/iw. Under the
// world domain "00" no 6 GHz channel is enabled and each cap is 20 dBm; under
// any country the 6 GHz channels 1 to 93 are enabled, with the caps of DE.
'use strict';

import { readfile } from 'fs';

const C = { NL80211_CMD_GET_WIPHY: 1, NL80211_CMD_GET_STATION: 17, NLM_F_DUMP: 0x300 };

const IFTYPE_EHT = [ { iftypes: { ap: true }, he_cap_phy: [ 0 ], eht_cap_phy: [ 0 ] } ];

function country_get() {
	return trim(readfile(getenv('IW_REG')) ?? '') || '00';
}

function freqs(first, last, step, enabled, power) {
	let list = [];
	for (let freq = first; freq <= last; freq += step)
		push(list, enabled ? { freq, max_tx_power: power } : { freq, disabled: true, max_tx_power: 0 });
	return list;
}

function wiphy_get() {
	let world = country_get() == '00';

	return {
		wiphy_name: 'phy0',
		wiphy_bands: [
			{ ht_capa: 1, iftype_data: IFTYPE_EHT, freqs: freqs(2412, 2472, 5, true, 2000) },
			{ ht_capa: 1, vht_mcs_set: 1, iftype_data: IFTYPE_EHT, freqs: [
				...freqs(5180, 5240, 20, true, world ? 2000 : 2300),
				...freqs(5500, 5700, 20, true, world ? 2000 : 2600)
			] },
			null,
			{ iftype_data: IFTYPE_EHT, freqs: [
				...freqs(5955, 6415, 20, !world, 2300),
				...freqs(6435, 7115, 20, false, 0)
			] }
		]
	};
}

export function request(cmd) {
	return (cmd == C.NL80211_CMD_GET_WIPHY) ? [ wiphy_get() ] : null;
};
export function error() { return null; };
export function listener() { return null; };
export { C as 'const' };
