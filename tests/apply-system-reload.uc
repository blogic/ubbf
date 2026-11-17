// Host test of the system reload of an apply. procd reloads system only after
// the reload_config at the end of an apply, so an apply that changes the render
// of system reloads it itself, before the render effects and the services:
// they then run with the hostname and the time zone of the render. At boot
// /var/run/uci holds no render. The stand-in of tests/apply-system-reload logs
// each call of /etc/init.d/system, of the service sysntpd and of reload_config.
'use strict';

import * as fs from 'fs';
import { describe, it, assert, beforeEach, afterEach } from 'utest';
import { state_clear } from 'test_env';
import { LIB_PATHS, process_read } from 'device_apply';

const REPO = fs.getcwd();
const STAND_IN = `${REPO}/tests/apply-system-reload/init-script`;
const WORK = '/tmp/apply-system-reload';
const BIN = `${WORK}/bin`;
const LOG = `${WORK}/log`;
const CONFIG_PATH = `${WORK}/config.json`;
const RUN_UCI = '/var/run/uci';
const INIT_D = '/etc/init.d';
const INIT_SCRIPTS = [ 'system', 'sysntpd' ];
const SYSTEM_PATH = '/etc/config/system';
const EFFECT_PATH = '/etc/ubbf/kernel-faults.json';
const ZONE = 'CET-1CEST,M3.5.0,M10.5.0/3';

// /etc/config/system of an OpenWrt image
const SYSTEM = "\nconfig system\n\toption hostname 'OpenWrt'\n\toption timezone 'GMT0'\n\toption zonename 'UTC'\n" +
	"\nconfig timeserver 'ntp'\n\toption enabled '1'\n\toption enable_server '0'\n\tlist server '0.openwrt.pool.ntp.org'\n";

const BOOT_CALLS = [
	'system reload render=new effect=absent',
	'sysntpd enable render=new effect=present',
	'sysntpd start render=new effect=present',
	'reload_config render=new effect=present'
];

function dir_clear(dir) {
	for (let name in fs.lsdir(dir) ?? [])
		fs.unlink(`${dir}/${name}`);
}

function config(hostname, zone) {
	return { Device: {
		DeviceInfo: { HostName: hostname, KernelFaults: { MaxKernelFaultEntries: '100' } },
		Time: { Enable: 'true', LocalTimeZone: zone }
	} };
}

function apply_run(cfg, options, stderr) {
	fs.writefile(CONFIG_PATH, sprintf('%J', cfg));
	fs.unlink(LOG);

	let env = `PATH=${BIN}:$PATH SYSTEM_RELOAD_LOG=${LOG} SYSTEM_RELOAD_EFFECT=${EFFECT_PATH}`;
	let r = process_read(`${env} ucode ${LIB_PATHS} ${REPO}/files/usr/libexec/ubbf/apply ${options ?? ''} ` +
		`${CONFIG_PATH} ${stderr ?? '2>&1'}`);

	r.calls = filter(split(fs.readfile(LOG) ?? '', '\n'), length);
	return r;
}

function system_reloads(r) {
	return length(filter(r.calls, (c) => substr(c, 0, 7) == 'system '));
}

describe('the system reload of an apply', () => {
	beforeEach(() => {
		state_clear();
		fs.mkdir('/etc/ubbf/shadow');

		for (let dir in [ WORK, BIN, RUN_UCI, INIT_D, fs.dirname(SYSTEM_PATH) ])
			fs.mkdir(dir);
		dir_clear(RUN_UCI);
		fs.symlink(STAND_IN, `${BIN}/reload_config`);
		for (let name in INIT_SCRIPTS)
			fs.symlink(STAND_IN, `${INIT_D}/${name}`);
		fs.writefile(SYSTEM_PATH, SYSTEM);
	});

	afterEach(() => {
		for (let name in INIT_SCRIPTS)
			fs.unlink(`${INIT_D}/${name}`);
		fs.rmdir(INIT_D);
		fs.unlink(SYSTEM_PATH);
		fs.rmdir(fs.dirname(SYSTEM_PATH));
		dir_clear(RUN_UCI);
		dir_clear(BIN);
		fs.rmdir(BIN);
		dir_clear(WORK);
		fs.rmdir(WORK);
		state_clear();
	});

	it('at boot reloads system once on the new render, before the effects and the services', () => {
		let r = apply_run(config('slot-1-agent', ZONE));

		assert.match([ 0, BOOT_CALLS ], [ r.rc, r.calls ], `the apply output: ${r.out}`);
		assert.match(true, index(fs.readfile(`${RUN_UCI}/system`), `'${ZONE}'`) >= 0,
			`${RUN_UCI}/system holds the zone of the render`);
	});

	it('does not reload system where the render of system is unchanged', () => {
		apply_run(config('slot-1-agent', ZONE));
		let r = apply_run(config('slot-1-agent', ZONE));

		assert.match([ 0, slice(BOOT_CALLS, 1) ], [ r.rc, r.calls ], `the apply output: ${r.out}`);
	});

	it('reloads system once where the zone or the hostname changes', () => {
		apply_run(config('slot-1-agent', 'GMT0'));
		let zone = apply_run(config('slot-1-agent', ZONE));
		let hostname = apply_run(config('slot-1-agent2', ZONE));

		assert.match([ 'system reload render=new effect=present', 1, 'system reload render=new effect=present', 1 ],
			[ zone.calls[0], system_reloads(zone), hostname.calls[0], system_reloads(hostname) ],
			`the calls: ${join('; ', zone.calls)} | ${join('; ', hostname.calls)}`);
	});

	it('a dry run reloads nothing and lists no reload', () => {
		let r = apply_run(config('slot-1-agent', ZONE), '--dry-run', '2> /dev/null');

		assert.match([ 0, [], [ 'effects', 'logs', 'services', 'uci' ], null ],
			[ r.rc, r.calls, sort(keys(json(r.out))), fs.stat(`${RUN_UCI}/system`) ],
			`the dry run output: ${r.out}`);
	});
});
