// Host test of the replacement of /var/run/uci by an apply. libuci reads
// /etc/config/<package> where /var/run/uci/<package> does not exist, so a
// reader during an apply must find the old or the new render of each package.
// The stand-in cp of tests/apply-run-uci logs each copy into /var/run/uci and
// what a reader finds before and after it.
'use strict';

import * as fs from 'fs';
import { describe, it, assert, beforeEach, afterEach } from 'utest';
import { state_clear } from 'test_env';
import { LIB_PATHS, process_read } from 'device_apply';
import { files_enumerate } from 'ubbf.tr181.DeviceInfo.VendorConfigFile';

const REPO = fs.getcwd();
const STAND_IN = `${REPO}/tests/apply-run-uci`;
const RUN_UCI = '/var/run/uci';
const NEW_DIR = '/tmp/ubbf/shadow';
const WORK = '/tmp/apply-run-uci';
const OLD_DIR = `${WORK}/old`;
const LOG = `${WORK}/log`;
const CONFIG_PATH = `${WORK}/config.json`;
const WATCH = [ 'network', 'wireless' ];
const OLD = {
	network: "\nconfig interface 'old'\n",
	wireless: "\nconfig wifi-device 'old'\n",
	retired: "\nconfig retired 'old'\n"
};
const SHADOW = {
	network: "\nconfig globals 'globals'\n",
	wireless: ''
};
const SYSTEM_PATH = '/etc/config/system';
const READ_OLD_OR_NEW = /^(before|after) [^ ]+ (old|new)$/;

function dir_clear(dir) {
	for (let name in fs.lsdir(dir) ?? [])
		fs.unlink(`${dir}/${name}`);
}

function apply_run(fail) {
	let env = `PATH=${STAND_IN}:$PATH RUN_UCI_LOG=${LOG} RUN_UCI_OLD=${OLD_DIR} RUN_UCI_WATCH='${join(' ', WATCH)}' ` +
		`RUN_UCI_FAIL=${fail ?? ''}`;
	let r = process_read(`${env} ucode ${LIB_PATHS} ${REPO}/files/usr/libexec/ubbf/apply ${CONFIG_PATH} 2>&1`);
	let lines = filter(split(fs.readfile(LOG) ?? '', '\n'), length);

	r.copies = map(filter(lines, (l) => substr(l, 0, 5) == 'copy '), (l) => substr(l, 5));
	r.reads = filter(lines, (l) => substr(l, 0, 5) != 'copy ');
	return r;
}

function temporary_name(path) {
	return fs.dirname(path) == RUN_UCI && substr(fs.basename(path), 0, 1) == '.';
}

describe('the replacement of /var/run/uci by an apply', () => {
	beforeEach(() => {
		state_clear();
		fs.mkdir('/etc/ubbf/shadow');
		for (let name, content in SHADOW)
			fs.writefile(`/etc/ubbf/shadow/${name}`, content);

		for (let dir in [ WORK, OLD_DIR, RUN_UCI ])
			fs.mkdir(dir);
		dir_clear(RUN_UCI);
		for (let name, content in OLD) {
			fs.writefile(`${OLD_DIR}/${name}`, content);
			fs.writefile(`${RUN_UCI}/${name}`, content);
		}
		fs.writefile(CONFIG_PATH, sprintf('%J', { Device: {} }));

		fs.mkdir(fs.dirname(SYSTEM_PATH));
		fs.writefile(SYSTEM_PATH, "\nconfig system\n");
		fs.chmod(SYSTEM_PATH, 0600);
	});

	afterEach(() => {
		fs.unlink(SYSTEM_PATH);
		fs.rmdir(fs.dirname(SYSTEM_PATH));
		dir_clear(RUN_UCI);
		dir_clear(OLD_DIR);
		fs.rmdir(OLD_DIR);
		dir_clear(WORK);
		fs.rmdir(WORK);
		state_clear();
	});

	it('a reader finds the old or the new render of each package, never none', () => {
		let r = apply_run();

		assert.match(0, r.rc, `the apply ends: ${r.out}`);
		assert.match(true, length(r.copies) > 0, `the apply copies into ${RUN_UCI}: ${r.out}`);
		assert.match([], filter(r.reads, (l) => !match(l, READ_OLD_OR_NEW)),
			`every read during the copies: ${join('; ', r.reads)}`);
		assert.match([], filter(r.copies, (c) => !temporary_name(c)),
			`each copy writes a temporary name in ${RUN_UCI}, never a package in place`);
		for (let name in WATCH)
			assert.match(fs.readfile(`${NEW_DIR}/${name}`), fs.readfile(`${RUN_UCI}/${name}`),
				`${RUN_UCI}/${name} holds the new render after the apply`);
	});

	it('removes the packages that the new render lacks and leaves no temporary name', () => {
		let r = apply_run();

		assert.match(0, r.rc, `the apply ends: ${r.out}`);
		assert.match([ null, [] ],
			[ fs.stat(`${RUN_UCI}/retired`), filter(fs.lsdir(RUN_UCI), (n) => substr(n, 0, 1) == '.') ],
			`${RUN_UCI} after the apply: ${join(' ', fs.lsdir(RUN_UCI))}`);
	});

	it('keeps the old render of a package whose copy fails', () => {
		let r = apply_run('network');

		assert.match([ 0, OLD.network, fs.readfile(`${NEW_DIR}/wireless`), [] ],
			[ r.rc, fs.readfile(`${RUN_UCI}/network`), fs.readfile(`${RUN_UCI}/wireless`),
				filter(fs.lsdir(RUN_UCI), (n) => substr(n, 0, 1) == '.') ],
			`the apply output: ${r.out}`);
	});

	it('keeps the mode of a render file', () => {
		let r = apply_run();

		assert.match('600', sprintf('%o', fs.stat(`${RUN_UCI}/system`)?.mode), `the apply output: ${r.out}`);
	});

	it('VendorConfigFile lists no temporary name of the apply', () => {
		let r = apply_run();
		let temporary = filter(r.copies, temporary_name);

		assert.match([ true, length(r.copies) ], [ length(temporary) > 0, length(temporary) ],
			`the temporary names: ${join(' ', r.copies)}`);
		for (let path in temporary)
			fs.writefile(path, OLD.network);

		let names = map(files_enumerate(), (f) => f.name);
		assert.match([ true, [] ], [ index(names, 'network') >= 0, filter(names, (n) => substr(n, 0, 1) == '.') ],
			`the VendorConfigFile names: ${join(' ', names)}`);
	});
});
