// Host test of the render logs of an apply: a real apply writes them to
// syslog, a dry run prints them in its JSON alone. tests/run.sh mounts an
// empty tmpfs on /run, so the test binds its own datagram socket at the target
// of /dev/log and reads what apply sends there.
'use strict';

import * as fs from 'fs';
import * as socket from 'socket';
import { describe, it, assert, beforeEach, afterEach } from 'utest';
import { LIB_PATHS, process_read } from 'device_apply';

const REPO = fs.getcwd();
const IW_REG = getenv('IW_REG');
const STAND_INS = `${REPO}/tests/regulatory-country`;
const CONFIG_PATH = '/tmp/ubbf/render-logs-config.json';
const SYSLOG_PATH = fs.readlink('/dev/log') ?? '/dev/log';
const PATH = 'soc/11300000.pcie/pci0000:00/0000:00:00.0/0000:01:00.0';
const WARNING = 'Radio radio2: channel 37 invalid for 160MHz, falling back to auto';
const LOG_WARNING = 28;
const LOG_INFO = 30;

// Without a country the apply sets none, so the render reads the world domain
// of tests/regulatory-country/nl80211.uc, which disables channel 37.
const RADIOS = {
	'3': { Enable: 'true', Name: 'radio2', OperatingFrequencyBand: '6GHz', OperatingStandards: 'ax,be',
		Channel: '37', AutoChannelEnable: 'false', OperatingChannelBandwidth: '160MHz', TransmitPower: '1',
		RegulatoryDomain: '' }
};

const CAPABILITIES = { radios: [
	{ band: '6g', path: PATH, name: 'radio2', radio: 2, phy: 'phy0', freq_ranges: [ [ 5900000, 7200000 ] ] }
] };

let syslog_sock;

function syslog_read() {
	let lines = [];
	for (let d = syslog_sock.recv(4096, socket.MSG_DONTWAIT); d; d = syslog_sock.recv(4096, socket.MSG_DONTWAIT)) {
		let m = match(d, /^<([0-9]+)>.* ubbf-apply: ([^\n]*)/);
		push(lines, m ? [ +m[1], m[2] ] : d);
	}
	return lines;
}

function apply_run(args) {
	return process_read(`ucode -L '${STAND_INS}/*.uc' ${LIB_PATHS} ${REPO}/files/usr/libexec/ubbf/apply ${args} 2>&1`);
}

describe('the render logs of an apply', () => {
	beforeEach(() => {
		fs.unlink(IW_REG);
		fs.mkdir('/etc/ubbf/shadow');
		fs.writefile('/tmp/ubbf/capabilities.json', sprintf('%J', CAPABILITIES));
		fs.writefile(CONFIG_PATH, sprintf('%J', { Device: { WiFi: { Radio: RADIOS } } }));

		system(`mkdir -p ${fs.dirname(SYSLOG_PATH)}`);
		fs.unlink(SYSLOG_PATH);
		syslog_sock = socket.listen({ path: SYSLOG_PATH });
	});

	afterEach(() => {
		syslog_sock?.close();
		syslog_sock = null;
		fs.unlink(SYSLOG_PATH);
	});

	it('a real apply writes each entry to syslog once, at its level', () => {
		let r = apply_run(CONFIG_PATH);

		assert.match([ [ LOG_WARNING, WARNING ], [ LOG_INFO, 'applying config' ], [ LOG_INFO, 'complete' ] ],
			syslog_read(), `the apply output: ${r.out}`);
		assert.match(-1, index(r.out, WARNING), 'no copy on stdout or stderr');
	});

	it('a dry run prints the entries in its JSON and writes none to syslog', () => {
		let r = apply_run(`--dry-run ${CONFIG_PATH}`);

		assert.match([ [ { level: 'warning', msg: WARNING } ], [] ], [ json(r.out).logs, syslog_read() ],
			`the dry run output: ${r.out}`);
	});
});
