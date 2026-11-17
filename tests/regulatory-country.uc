// Host test of the regulatory country of an apply. At boot the apply runs
// before any radio sets the country, under the world domain, which disables
// every 6 GHz channel. A real apply sets the country of the enabled radios
// before the render, so that the render reads the channels and power limits
// of that country; a dry run sets nothing. tests/bin/iw stands in for the
// kernel's domain, and tests/regulatory-country/nl80211.uc gives a wiphy dump
// that follows it.
'use strict';

import * as fs from 'fs';
import { describe, it, assert, beforeEach } from 'utest';
import { radio_country, radios_country } from 'ubbf.utils.wifi_radio';
import { regulatory_country_get, regulatory_country_set } from 'ubbf.utils.wifi';
import { LIB_PATHS, process_read } from 'device_apply';

const REPO = fs.getcwd();
const IW_LOG = getenv('IW_LOG');
const IW_REG = getenv('IW_REG');
const STAND_INS = `${REPO}/tests/regulatory-country`;
const CONFIG_PATH = '/tmp/ubbf/regulatory-config.json';
const BATCH_PATH = '/tmp/ubbf/uci.batch';
const PATH = 'soc/11300000.pcie/pci0000:00/0000:00:00.0/0000:01:00.0';

// The Device.WiFi.Radio rows of slot-1-dut's datastore
const RADIOS = {
	'1': { Enable: 'true', Name: 'radio0', OperatingFrequencyBand: '2.4GHz', OperatingStandards: 'g,n,ax,be',
		Channel: '1', AutoChannelEnable: 'false', OperatingChannelBandwidth: '20MHz', TransmitPower: '1',
		RegulatoryDomain: 'DE ' },
	'2': { Enable: 'true', Name: 'radio1', OperatingFrequencyBand: '5GHz', OperatingStandards: 'a,n,ac,ax,be',
		Channel: '36', AutoChannelEnable: 'false', OperatingChannelBandwidth: '80MHz', TransmitPower: '1',
		RegulatoryDomain: 'DE ' },
	'3': { Enable: 'true', Name: 'radio2', OperatingFrequencyBand: '6GHz', OperatingStandards: 'ax,be',
		Channel: '37', AutoChannelEnable: 'false', OperatingChannelBandwidth: '160MHz', TransmitPower: '1',
		RegulatoryDomain: 'DE ' }
};

const CAPABILITIES = { radios: [
	{ band: '2g', path: PATH, name: 'radio0', radio: 0, phy: 'phy0', freq_ranges: [ [ 2400000, 2500000 ] ] },
	{ band: '5g', path: PATH, name: 'radio1', radio: 1, phy: 'phy0', freq_ranges: [ [ 5000000, 5900000 ] ] },
	{ band: '6g', path: PATH, name: 'radio2', radio: 2, phy: 'phy0', freq_ranges: [ [ 5900000, 7200000 ] ] }
] };

const RENDER_DE = [
	'set wireless.radio0.channel=1', "set wireless.radio0.htmode='EHT20'", 'set wireless.radio0.txpower=1',
	'set wireless.radio1.channel=36', "set wireless.radio1.htmode='EHT80'", 'set wireless.radio1.txpower=6',
	'set wireless.radio2.channel=37', "set wireless.radio2.htmode='EHT160'", 'set wireless.radio2.txpower=3'
];

const RENDER_WORLD = [
	'set wireless.radio0.channel=1', "set wireless.radio0.htmode='EHT20'", 'set wireless.radio0.txpower=1',
	'set wireless.radio1.channel=36', "set wireless.radio1.htmode='EHT80'", 'set wireless.radio1.txpower=1',
	"set wireless.radio2.channel='auto'", "set wireless.radio2.htmode='EHT20'"
];

function iw_log() {
	return filter(split(fs.readfile(IW_LOG) ?? '', '\n'), (line) => line != '');
}

function radio_lines(batch) {
	return filter(split(batch ?? '', '\n'), (line) => match(line, /^set wireless\.radio[0-9]\.(channel|htmode|txpower)=/));
}

function apply_run(args, stderr) {
	return process_read(`ucode -L '${STAND_INS}/*.uc' ${LIB_PATHS} ${REPO}/files/usr/libexec/ubbf/apply ${args} ${stderr}`);
}

describe('the country of the radios', () => {
	it('reads the first two characters of RegulatoryDomain in upper case', () => {
		assert.match([ 'DE', 'US', null, null ], [
			radio_country({ RegulatoryDomain: 'DE ' }),
			radio_country({ RegulatoryDomain: 'us' }),
			radio_country({ RegulatoryDomain: '' }),
			radio_country({})
		]);
	});

	it('takes the enabled radio with the lowest instance number that names a country', () => {
		assert.match('US', radios_country({
			'10': { Enable: 'true', RegulatoryDomain: 'DE ' },
			'2': { Enable: 'true', RegulatoryDomain: 'US ' },
			'1': { Enable: 'false', RegulatoryDomain: 'FR ' }
		}), 'instance 2 before instance 10, and not the disabled instance 1');
		assert.match('DE', radios_country({
			'1': { Enable: 'true', RegulatoryDomain: '' },
			'2': { Enable: 'true', RegulatoryDomain: 'DE ' }
		}), 'a radio without a country gives none');
		assert.match(null, radios_country({ '1': { Enable: 'false', RegulatoryDomain: 'DE ' } }), 'no enabled radio');
		assert.match(null, radios_country(null), 'no radio');
	});
});

describe('regulatory_country_set', () => {
	beforeEach(() => {
		for (let path in [ IW_LOG, IW_REG, `${IW_REG}.delay`, `${IW_REG}.pending`, `${IW_REG}.ignore` ])
			fs.unlink(path);
	});

	it('sets nothing where the kernel reports the country', () => {
		fs.writefile(IW_REG, 'DE\n');
		assert.match([ true, [] ], [ regulatory_country_set('DE'), iw_log() ]);
	});

	it('sets a country that the kernel does not report yet', () => {
		assert.match([ '00', true, [ 'reg set DE' ], 'DE' ],
			[ regulatory_country_get(), regulatory_country_set('DE'), iw_log(), regulatory_country_get() ]);
	});

	it('waits until the kernel reports the country', () => {
		fs.writefile(`${IW_REG}.delay`, '3\n');
		assert.match([ true, [ 'reg set DE' ], 'DE' ],
			[ regulatory_country_set('DE'), iw_log(), regulatory_country_get() ]);
	});

	it('gives up after the wait where the kernel ignores the country', () => {
		fs.writefile(`${IW_REG}.ignore`, '');
		assert.match([ false, [ 'reg set XX' ], '00' ],
			[ regulatory_country_set('XX', 300), iw_log(), regulatory_country_get() ]);
	});
});

describe('apply under the world domain of a boot', () => {
	beforeEach(() => {
		for (let path in [ IW_LOG, IW_REG, `${IW_REG}.delay`, `${IW_REG}.pending`, `${IW_REG}.ignore`, BATCH_PATH ])
			fs.unlink(path);
		fs.mkdir('/etc/ubbf/shadow');
		fs.writefile('/tmp/ubbf/capabilities.json', sprintf('%J', CAPABILITIES));
		fs.writefile(CONFIG_PATH, sprintf('%J', { Device: { WiFi: { Radio: RADIOS } } }));
	});

	it('sets the country before the render, which renders the 6 GHz radio of the datastore', () => {
		let r = apply_run(CONFIG_PATH, '2>&1');

		assert.match([ [ 'reg set DE' ], RENDER_DE ], [ iw_log(), radio_lines(fs.readfile(BATCH_PATH)) ],
			`the apply output: ${r.out}`);
	});

	it('sets nothing in a dry run, which renders under the domain in force', () => {
		let r = apply_run(`--dry-run ${CONFIG_PATH}`, '2> /dev/null');
		let dry = json(r.out);

		assert.match([ [], RENDER_WORLD ], [ iw_log(), radio_lines(dry.uci) ], `the dry run output: ${r.out}`);
	});
});
