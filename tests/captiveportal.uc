// Host test of the captiveportal module: Status, the firewall hook, the
// client rows and Disconnect(), the render of uspot and fw4, and the pages
// of the uwsd backend, with the UAM redirects. A ubus mock answers for
// uspot and uspotfilter.
'use strict';

import { describe, it, assert, mock, beforeEach } from 'utest';
import { state_clear } from 'test_env';
import * as ubbf from 'ubbf';
import * as digest from 'digest';
import { generate } from 'ubbf.render.renderer';
import { onRequest, onBody } from '/usr/share/ucode/ubbf/modules/captiveportal/files/usr/share/ucode/ubbf/captiveportal/uwsd-handler.uc';

// This process numbers rows, as the agent does.
ubbf.instance_map_own(true);

const MAC = 'aa:bb:cc:dd:ee:01';
const DEFAULTS = {
	Enable: 'false', Status: 'Disabled', URL: '', X_UBBF_Interface: '',
	X_UBBF_AuthMode: 'ClickToContinue', X_UBBF_IdleTimeout: '600',
	X_UBBF_SessionTimeout: '0', X_UBBF_ClientNumberOfEntries: '0'
};

const api = {
	ubbf,
	utils: {},
	schema: (k) => k,
	schema_defaults: (k) => (k == 'CaptivePortal_UAM') ? { Port: '3990', Secret: '' } : { ...DEFAULTS },
	model: {},
	operations: {}
};
include('/usr/share/ucode/ubbf/modules/captiveportal/handler.uc', { ubbf_module: api });

const portal = api.model['Device.CaptivePortal'];
const client = api.model['Device.CaptivePortal.X_UBBF_Client.{i}'];
const disconnect = api.operations['Device.CaptivePortal.X_UBBF_Client.{i}.Disconnect()'].handler;

function config(portal_config) {
	return { Device: {
		IP: { Interface: {
			'1': { Enable: 'true', Name: 'wan', Upstream: 'true' },
			'3': { Enable: 'true', Name: 'guest' }
		} },
		CaptivePortal: portal_config
	} };
}

const ENABLED = { Enable: 'true', X_UBBF_Interface: 'Device.IP.Interface.3' };

/**
 * Stands in for uspot and uspotfilter. The handler of the data model calls
 * with three arguments, the uwsd backend with one object.
 */
function spot_set(state) {
	let calls = [];
	let failed;

	mock.global.patch('ubus', { behavior: {
		call: (object, method, data) => {
			if (type(object) == 'object') {
				method = object.method;
				data = object.data;
				object = object.object;
			}

			push(calls, { object, method, data });
			failed = (state.fail == method);
			if (failed)
				return null;

			switch (method) {
			case 'state_get':
				return state.down ? null : { captive: 1 };
			case 'peer_lookup':
				return state.mac ? { mac: state.mac, uspot: 'captive' } : {};
			case 'client_get':
				if (!data.address)
					return state.clients ?? {};
				return state.clients?.[data.address] ?? {};
			case 'client_auth':
				if (state.password && data.password != state.password)
					return { 'access-accept': 0 };
				return { 'access-accept': 1 };
			case 'client_enable':
				state.clients ??= {};
				state.clients[data.address] = { sessionid: 's1', client_ip: '192.168.100.50', duration: 0 };
				return null;
			case 'client_remove':
				delete state.clients?.[data.address];
				return null;
			}

			return null;
		},
		error: () => failed ? 'Not found' : null
	} });

	return calls;
}

function request_new(body_headers, local_port) {
	let request = {
		store: null,
		sent: null,
		info: () => ({
			peer_address: '::ffff:192.168.100.50', local_address: '::ffff:192.168.100.1',
			local_device: 'br-guest', local_port: local_port ?? 80
		}),
		header: (name) => body_headers?.[name],
		data: function(...args) {
			if (length(args))
				this.store = args[0];
			return this.store;
		},
		reply: function(headers, body) {
			this.sent = { headers, body };
			return true;
		}
	};

	return request;
}

const UAM_SECTION = {
	'.type': 'uspot', auth_mode: 'uam', uam_server: 'http://172.16.100.3:3991/', uam_port: '3990',
	uam_secret: 'uamsecret', challenge: 'AABBCC000001', nasid: 'ubbf-testbed', nasmac: 'AA-BB-CC-00-00-01'
};
const CHALLENGE = uc(digest.md5(UAM_SECTION.challenge + MAC));

function uam_set() {
	mock.global.patch('uci', { data: { uspot: { captive: UAM_SECTION } } });
}

/**
 * Hides a password the way a UAM login server does: XOR with the MD5 of
 * the challenge bytes and the UAM secret.
 */
function password_hide(password) {
	let key = hexdec(digest.md5(hexdec(CHALLENGE) + UAM_SECTION.uam_secret));
	let hidden = '';

	for (let i = 0; i < length(password); i++)
		hidden += chr(ord(password, i) ^ ord(key, i));

	return hexenc(hidden);
}

beforeEach(() => {
	mock.global.patch('uci', { data: { uspot: { captive: { '.type': 'uspot', auth_mode: 'click-to-continue' } } } });
	state_clear();
});

describe('captiveportal data model', () => {
	it('reports Disabled, Error and Enabled', () => {
		spot_set({});
		assert.match('Disabled', portal.get({ config: null }).Status);
		assert.match('Error', portal.get({ config: { Enable: 'true' } }).Status);
		assert.match('Enabled', portal.get({ config: ENABLED }).Status);
	});

	it('reports Error for RADIUS without a server or its secret', () => {
		spot_set({});
		let radius = { ...ENABLED, X_UBBF_AuthMode: 'RADIUS' };

		assert.match('Error', portal.get({ config: radius }).Status);
		assert.match('Error', portal.get({ config: { ...radius, X_UBBF_RADIUS: { ServerAddress: '172.16.100.1' } } }).Status);
		assert.match('Enabled', portal.get({ config: { ...radius, X_UBBF_RADIUS: { ServerAddress: '172.16.100.1', Secret: 's' } } }).Status);
	});

	it('reports Error_URLEmpty for UAM without a URL', () => {
		spot_set({});
		let uam = { ...ENABLED, X_UBBF_AuthMode: 'UAM', X_UBBF_RADIUS: { ServerAddress: '172.16.100.1', Secret: 's' } };

		assert.match('Error_URLEmpty', portal.get({ config: uam }).Status);
		assert.match('Enabled', portal.get({ config: { ...uam, URL: 'http://172.16.100.3:3991/' } }).Status);
	});

	it('claims the UAM port as well in UAM mode', () => {
		let uam = {
			...ENABLED, X_UBBF_AuthMode: 'UAM', URL: 'http://172.16.100.3:3991/',
			X_UBBF_RADIUS: { ServerAddress: '172.16.100.1', Secret: 's' }
		};
		let claims = portal.firewall(uam, config(uam), 'Device.CaptivePortal');

		assert.match([ '80', '3990' ], map(claims, (c) => c.DestPort));
		assert.match('4000', portal.firewall({ ...uam, X_UBBF_UAM: { Port: '4000' } }, config(uam), '')[1].DestPort);
	});

	it('reports Error while uspot is down', () => {
		spot_set({ down: true });
		assert.match('Error', portal.get({ config: ENABLED }).Status);
	});

	it('accepts only an IP interface as X_UBBF_Interface', () => {
		assert.match(0, portal.set({ param: 'X_UBBF_Interface', value: 'Device.IP.Interface.3' }));
		assert.match(0, portal.set({ param: 'X_UBBF_Interface', value: '' }));
		assert.match(-1, portal.set({ param: 'X_UBBF_Interface', value: 'Device.WiFi.SSID.1' }));
	});

	it('accepts IP addresses and prefixes in AllowedList, no host name', () => {
		assert.match(0, portal.set({ param: 'AllowedList', value: '' }));
		assert.match(0, portal.set({ param: 'AllowedList', value: '172.16.100.1,10.0.0.0/8,2001:db8::/32' }));
		assert.match(-1, portal.set({ param: 'AllowedList', value: 'portal.example.org' }));
		assert.match(-1, portal.set({ param: 'AllowedList', value: '10.0.0.0/33' }));
		assert.match(-1, portal.set({ param: 'AllowedList', value: '10.0.0.1,1.2.3' }));
	});

	it('claims port 80 on the captive interface while enabled', () => {
		let root = config(ENABLED);

		assert.match(null, portal.firewall({}, root, 'Device.CaptivePortal'));
		assert.match([ {
			type: 'Service', alias: 'cpe-captiveportal-http-guest',
			Interface: 'Device.IP.Interface.3', Protocol: '6', DestPort: '80', Action: 'Accept'
		} ], portal.firewall(ENABLED, root, 'Device.CaptivePortal'));
	});

	it('lists the clients and disconnects one', () => {
		let state = { clients: { [MAC]: { sessionid: 's1', username: 'testuser', client_ip: '192.168.100.50', duration: 12, seconds_remaining: 48 } } };
		let calls = spot_set(state);
		let rows = client.get({ instance: null });

		assert.match([ '1' ], keys(rows));
		assert.match({ MACAddress: MAC, IPAddress: '192.168.100.50', UserName: 'testuser', SessionID: 's1', Duration: '12', SecondsRemaining: '48' }, rows['1']);
		assert.match(MAC, client.get({ instance: 1 }).MACAddress);
		assert.match(null, client.get({ instance: 2 }));

		assert.match(null, disconnect({}, '', [ 2 ], {}));
		assert.match({}, disconnect({}, '', [ 1 ], {}));
		assert.match({ uspot: 'captive', address: MAC }, calls[-1].data);
		assert.match({}, client.get({ instance: null }));
	});
});

describe('captiveportal render', () => {
	it('stops the daemons while disabled', () => {
		let uci = generate(config({ Enable: 'false', X_UBBF_Interface: 'Device.IP.Interface.3' }), []).uci;

		assert.match(false, !!match(uci, /uspot\.captive/));
		assert.match(false, !!match(uci, /CaptivePortal-Redirect/));
	});

	it('renders uspot and the fw4 sections', () => {
		let uci = generate(config({ ...ENABLED, X_UBBF_SessionTimeout: '3600' }), []).uci;

		assert.match(true, !!match(uci, /set uspot\.captive='?uspot/));
		assert.match(true, !!match(uci, /uspot\.captive\.auth_mode='click-to-continue'/));
		assert.match(true, !!match(uci, /uspot\.captive\.interface='guest'/));
		assert.match(true, !!match(uci, /uspot\.captive\.session_timeout=3600/));
		assert.match(true, !!match(uci, /firewall\.uspot\.match='src_mac'/));
		assert.match(true, !!match(uci, /firewall\.@redirect\[-1\]\.ipset='!uspot'/));
		assert.match(true, !!match(uci, /firewall\.@rule\[-1\]\.name='CaptivePortal-Reject-Unauthenticated'/));
	});

	it('renders AllowedList as one set and one rule per address family, before the reject rule', () => {
		let uci = generate(config({ ...ENABLED, AllowedList: '172.16.100.1,10.0.0.0/8,2001:db8::/32' }), []).uci;

		assert.match(true, !!match(uci, /firewall\.uspot_allow4\.match='dest_net'/));
		assert.match(true, !!match(uci, /firewall\.uspot_allow4\.entry='172\.16\.100\.1'/));
		assert.match(true, !!match(uci, /firewall\.uspot_allow4\.entry='10\.0\.0\.0\/8'/));
		assert.match(true, !!match(uci, /firewall\.uspot_allow6\.entry='2001:db8::\/32'/));
		assert.match(true, !!match(uci, /firewall\.@rule\[-1\]\.ipset='uspot_allow4'/));
		assert.match(true, index(uci, 'CaptivePortal-AllowedList-IPv6') < index(uci, 'CaptivePortal-Reject-Unauthenticated'));
		assert.match(false, !!match(generate(config(ENABLED), []).uci, /uspot_allow/));
	});

	it('renders the RADIUS servers and masks their secrets', () => {
		let radius = {
			ServerAddress: '172.16.100.1', Secret: 'authsecret',
			AccountingServerAddress: '172.16.100.1', AccountingSecret: 'acctsecret',
			NASIdentifier: 'ubbf-testbed'
		};
		let out = generate(config({ ...ENABLED, X_UBBF_AuthMode: 'RADIUS', X_UBBF_RADIUS: radius }), []);

		assert.match(true, !!match(out.uci, /uspot\.captive\.auth_mode='radius'/));
		assert.match(true, !!match(out.uci, /uspot\.captive\.auth_server='172\.16\.100\.1'/));
		assert.match(true, !!match(out.uci, /uspot\.captive\.auth_port=1812/));
		assert.match(true, !!match(out.uci, /uspot\.captive\.auth_secret='authsecret'/));
		assert.match(true, !!match(out.uci, /uspot\.captive\.acct_port=1813/));
		assert.match(true, !!match(out.uci, /uspot\.captive\.nasid='ubbf-testbed'/));
		assert.match(true, !!match(out.uci, /uspot\.captive\.nasmac='[0-9A-F-]{17}'/));
		assert.match(false, !!match(out.uci_masked, /authsecret|acctsecret/));
	});

	it('renders the UAM options with the RADIUS servers', () => {
		let out = generate(config({
			...ENABLED, X_UBBF_AuthMode: 'UAM', URL: 'http://172.16.100.3:3991/',
			X_UBBF_RADIUS: { ServerAddress: '172.16.100.1', Secret: 'authsecret' },
			X_UBBF_UAM: { Secret: 'uamsecret' }
		}), []);

		assert.match(true, !!match(out.uci, /uspot\.captive\.auth_mode='uam'/));
		assert.match(true, !!match(out.uci, /uspot\.captive\.uam_server='http:\/\/172\.16\.100\.3:3991\/'/));
		assert.match(true, !!match(out.uci, /uspot\.captive\.uam_port=3990/));
		assert.match(true, !!match(out.uci, /uspot\.captive\.auth_server='172\.16\.100\.1'/));
		assert.match(true, !!match(out.uci, /uspot\.captive\.uam_secret='uamsecret'/));
		assert.match(false, !!match(out.uci_masked, /uamsecret/));
		assert.match(false, !!match(generate(config({ ...ENABLED, X_UBBF_AuthMode: 'UAM',
			X_UBBF_RADIUS: { ServerAddress: '172.16.100.1', Secret: 's' } }), []).uci, /uspot\.captive/));
	});

	it('renders no portal for RADIUS without a server', () => {
		let uci = generate(config({ ...ENABLED, X_UBBF_AuthMode: 'RADIUS' }), []).uci;

		assert.match(false, !!match(uci, /uspot\.captive/));
		assert.match(false, !!match(uci, /CaptivePortal-Redirect/));
	});
});

describe('captiveportal pages', () => {
	it('redirects another page to the portal page', () => {
		spot_set({});
		let request = request_new({ Host: 'example.org' });

		onRequest(request, 'GET', '/a?b=1');
		assert.match('302 Found', request.sent.headers.Status);
		assert.match('http://192.168.100.1/hotspot?redir=http%3A%2F%2Fexample.org%2Fa%3Fb%3D1', request.sent.headers.Location);
	});

	it('shows the terms to a new client and escapes the target', () => {
		spot_set({ mac: MAC });
		let request = request_new({});

		onRequest(request, 'GET', '/hotspot?redir=http%3A%2F%2Fexample.org%2F%22%3E');
		assert.match('200 OK', request.sent.headers.Status);
		assert.match(true, index(request.sent.body, 'name="accept_terms"') >= 0);
		assert.match(true, index(request.sent.body, 'value="http://example.org/&quot;&gt;"') >= 0);
	});

	it('gives access after the terms are accepted', () => {
		let state = { mac: MAC };
		let calls = spot_set(state);
		let request = request_new({ 'Content-Length': '33' });

		onRequest(request, 'POST', '/hotspot');
		assert.match(null, request.sent);
		onBody(request, 'action=click&accept_terms=clicked');
		assert.match('200 OK', request.sent.headers.Status);
		assert.match(true, index(request.sent.body, 'id="connected"') >= 0);
		assert.match([ 'client_auth', 'client_enable' ], map(slice(calls, -2), (c) => c.method));
		assert.match('192.168.100.50', calls[-2].data.client_ip);
		assert.match(null, calls[-2].data.username);

		request = request_new({});
		onRequest(request, 'GET', '/hotspot');
		assert.match(true, index(request.sent.body, 'id="connected"') >= 0);
	});

	it('asks again when the terms are not accepted', () => {
		spot_set({ mac: MAC });
		let request = request_new({ 'Content-Length': '12' });

		onRequest(request, 'POST', '/hotspot');
		onBody(request, 'action=click');
		assert.match(true, index(request.sent.body, 'class="error"') >= 0);
	});

	it('answers 503 while uspot is down or refuses the client', () => {
		spot_set({ mac: MAC, down: true });
		let request = request_new({});

		onRequest(request, 'GET', '/hotspot');
		assert.match('503 Service Unavailable', request.sent.headers.Status);

		spot_set({ mac: MAC, fail: 'client_enable' });
		request = request_new({ 'Content-Length': '33' });
		onRequest(request, 'POST', '/hotspot');
		onBody(request, 'action=click&accept_terms=clicked');
		assert.match('503 Service Unavailable', request.sent.headers.Status);
	});

	it('asks for a login in RADIUS mode and refuses a wrong password', () => {
		mock.global.patch('uci', { data: { uspot: { captive: { '.type': 'uspot', auth_mode: 'radius' } } } });
		let state = { mac: MAC, password: 'testpass' };
		let calls = spot_set(state);
		let request = request_new({});

		onRequest(request, 'GET', '/hotspot');
		assert.match(true, index(request.sent.body, 'name="username"') >= 0);
		assert.match(false, index(request.sent.body, 'class="error"') >= 0);

		request = request_new({ 'Content-Length': '44' });
		onRequest(request, 'POST', '/hotspot');
		onBody(request, 'action=radius&username=testuser&password=bad');
		assert.match(true, index(request.sent.body, 'class="error"') >= 0);
		assert.match(null, state.clients);

		request = request_new({ 'Content-Length': '49' });
		onRequest(request, 'POST', '/hotspot');
		onBody(request, 'action=radius&username=testuser&password=testpass');
		assert.match(true, index(request.sent.body, 'id="connected"') >= 0);
		assert.match('testuser', calls[-2].data.username);
		assert.match('testpass', calls[-2].data.password);
	});

	it('sends a UAM client to the login server with a checked URL', () => {
		uam_set();
		spot_set({ mac: MAC });
		let request = request_new({});

		onRequest(request, 'GET', '/hotspot?redir=http%3A%2F%2Fexample.org%2F');
		assert.match('302 Found', request.sent.headers.Status);

		let m = match(request.sent.headers.Location, /^(.*)&md=([0-9A-F]{32})$/);

		assert.match(uc(digest.md5(m[1] + 'uamsecret')), m[2]);
		assert.match(true, index(m[1], 'http://172.16.100.3:3991/?res=notyet&uamip=192.168.100.1&uamport=3990&challenge=' + CHALLENGE) == 0);
		assert.match(true, index(m[1], `&mac=${MAC}&ip=192.168.100.50&called=AA-BB-CC-00-00-01&nasid=ubbf-testbed&sessionid=`) > 0);
		assert.match(true, index(m[1], '&userurl=http%3A%2F%2Fexample.org%2F') > 0);
	});

	it('logs a UAM client on with a hidden password and off again', () => {
		uam_set();
		let state = { mac: MAC, password: 'testpass' };
		let calls = spot_set(state);
		let request = request_new({}, 3990);

		onRequest(request, 'GET', `/logon?username=testuser&password=${password_hide('wrong')}`);
		assert.match(true, index(request.sent.headers.Location, '?res=reject&') > 0);
		assert.match(null, state.clients);

		request = request_new({}, 3990);
		onRequest(request, 'GET', `/logon?username=testuser&password=${password_hide('testpass')}`);
		assert.match(true, index(request.sent.headers.Location, '?res=success&') > 0);
		assert.match('testpass', calls[-2].data.password);
		assert.match(1, length(state.clients));

		request = request_new({});
		onRequest(request, 'GET', '/hotspot');
		assert.match(true, index(request.sent.headers.Location, '?res=already&') > 0);

		request = request_new({}, 3990);
		onRequest(request, 'GET', '/logoff');
		assert.match(true, index(request.sent.headers.Location, '?res=logoff&') > 0);
		assert.match(0, length(state.clients));

		request = request_new({}, 3990);
		onRequest(request, 'GET', '/other');
		assert.match('404 Not Found', request.sent.headers.Status);
	});

	it('refuses a body that is too large', () => {
		spot_set({ mac: MAC });
		let request = request_new({ 'Content-Length': '5000' });

		onRequest(request, 'POST', '/hotspot');
		assert.match('413 Payload Too Large', request.sent.headers.Status);
	});
});
