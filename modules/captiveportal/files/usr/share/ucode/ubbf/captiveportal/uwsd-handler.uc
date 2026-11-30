'use strict';

// uwsd run-script backend for the pages of the captive portal. Stateless:
// uspot holds the sessions, uspotfilter the firewall set. The firewall
// redirects port 80 of each client that is not authenticated to this
// listener, so a request can name any host.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { readfile } from 'fs';

const USPOT = 'captive';
const PORTAL_PATH = '/hotspot';
const BODY_MAX = 4096;
const ARP_TABLE = '/proc/net/arp';
const ARP_INCOMPLETE = '00:00:00:00:00:00';
const MAPPED_PREFIX = '::ffff:';

const HTML_ENTITIES = {
	'&': '&amp;',
	'<': '&lt;',
	'>': '&gt;',
	'"': '&quot;',
	"'": '&#39;'
};

/**
 * Escapes a string for HTML text and attribute values.
 *
 * @param {string} text - Text
 * @returns {string} Escaped text
 */
function html_escape(text) {
	return replace(text ?? '', /[&<>"']/g, (c) => HTML_ENTITIES[c]);
}

/**
 * Percent-encodes a string for a query value.
 *
 * @param {string} text - Text
 * @returns {string} Encoded text
 */
function url_encode(text) {
	return replace(text ?? '', /[^A-Za-z0-9_.~-]/g, (c) => sprintf('%%%02X', ord(c)));
}

/**
 * Decodes a query or form value. A NUL byte becomes a space.
 *
 * @param {string} text - Encoded text
 * @returns {string} Decoded text
 */
function url_decode(text) {
	return replace(replace(text ?? '', /\+/g, ' '),
		/%([[:xdigit:]][[:xdigit:]])/g, (m, h) => chr(hex(h) || 0x20));
}

/**
 * Parses `a=b&c=d` into an object.
 *
 * @param {string} text - Query string or form body
 * @returns {object} Decoded values by name
 */
function form_parse(text) {
	let form = {};

	for (let chunk in split(text ?? '', '&')) {
		let m = match(chunk, /^([^=]+)=(.*)$/);

		if (m)
			form[url_decode(m[1])] = url_decode(m[2]);
	}

	return form;
}

/**
 * Removes the IPv4-mapped prefix that a dual-stack listener reports.
 *
 * @param {string} address - Address from uwsd
 * @returns {string} Address
 */
function address_plain(address) {
	if (index(address ?? '', MAPPED_PREFIX) == 0)
		return substr(address, length(MAPPED_PREFIX));

	return address ?? '';
}

/**
 * Finds the MAC address of a neighbour in the kernel ARP table.
 *
 * @param {string} ip - IPv4 address of the client
 * @param {string} device - Device of the listener, null for any
 * @returns {string|null} MAC address in lower case
 */
function arp_lookup(ip, device) {
	for (let line in split(readfile(ARP_TABLE) ?? '', '\n')) {
		let fields = split(trim(line), /[ \t]+/);

		if (fields[0] != ip || fields[3] == ARP_INCOMPLETE)
			continue;
		if (device && fields[5] != device)
			continue;

		return lc(fields[3]);
	}

	return null;
}

/**
 * Calls a ubus method of uspot or uspotfilter.
 *
 * @param {string} object - ubus object
 * @param {string} method - Method
 * @param {object} data - Arguments
 * @returns {object|null} Reply
 */
function spot_call(object, method, data) {
	return ubus.call({ object, method, data });
}

/**
 * Sends an HTML page.
 *
 * @param {object} request - uwsd request
 * @param {string} status - Status line, `NNN reason`
 * @param {string} title - Page title
 * @param {string} body - HTML of the page body
 * @returns {*} Result of the reply
 */
function page_reply(request, status, title, body) {
	return request.reply({
		'Status': status,
		'Content-Type': 'text/html; charset=UTF-8',
		'Cache-Control': 'no-store',
		'Connection': 'close'
	}, `<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${html_escape(title)}</title>
<style>
body { font-family: sans-serif; max-width: 30em; margin: 3em auto; padding: 0 1em; }
.error { color: #b00020; }
</style>
</head>
<body>
<h1>${html_escape(title)}</h1>
${body}
</body>
</html>
`);
}

/**
 * Sends the page for a portal that cannot serve the client.
 *
 * @param {object} request - uwsd request
 * @returns {*} Result of the reply
 */
function unavailable_reply(request) {
	return page_reply(request, '503 Service Unavailable', 'Not available',
		'<p>Internet access is not available at the moment.</p>');
}

/**
 * Sends the page of an authenticated client.
 *
 * @param {object} request - uwsd request
 * @param {object} form - Query or form values
 * @returns {*} Result of the reply
 */
function connected_reply(request, form) {
	let body = '<p id="connected">You have access to the Internet.</p>';

	if (match(form.redir ?? '', /^https?:\/\//))
		body += `\n<p><a href="${html_escape(form.redir)}">Continue</a></p>`;

	return page_reply(request, '200 OK', 'Connected', body);
}

/**
 * Sends the page that asks the client to accept the terms.
 *
 * @param {object} request - uwsd request
 * @param {object} form - Query or form values
 * @returns {*} Result of the reply
 */
function click_reply(request, form) {
	let body = '';

	if (form.action == 'click')
		body += '<p class="error">Accept the terms of use to continue.</p>\n';

	body += `<p>To access the Internet you must accept the terms of use.</p>
<form action="${PORTAL_PATH}" method="post">
<p><label><input type="checkbox" name="accept_terms" value="clicked"> I accept the terms of use.</label></p>
<input type="hidden" name="action" value="click">
`;
	if (form.redir)
		body += `<input type="hidden" name="redir" value="${html_escape(form.redir)}">\n`;
	body += '<p><input type="submit" value="Continue"></p>\n</form>';

	return page_reply(request, '200 OK', 'Welcome', body);
}

/**
 * Sends the page that asks the client for a user name and a password.
 *
 * @param {object} request - uwsd request
 * @param {object} form - Query or form values
 * @returns {*} Result of the reply
 */
function login_reply(request, form) {
	let body = '';

	if (form.action == 'radius')
		body += '<p class="error">The user name or the password is not correct.</p>\n';

	body += `<p>Log in to access the Internet.</p>
<form action="${PORTAL_PATH}" method="post">
<p><label>User name <input type="text" name="username" autocomplete="username"></label></p>
<p><label>Password <input type="password" name="password" autocomplete="current-password"></label></p>
<input type="hidden" name="action" value="radius">
`;
	if (form.redir)
		body += `<input type="hidden" name="redir" value="${html_escape(form.redir)}">\n`;
	body += '<p><input type="submit" value="Log in"></p>\n</form>';

	return page_reply(request, '200 OK', 'Log in', body);
}

/**
 * Sends a client that asked for another page to the portal page.
 *
 * @param {object} request - uwsd request
 * @param {string} uri - Request URI
 * @returns {*} Result of the reply
 */
function portal_redirect(request, uri) {
	let local = address_plain(request.info().local_address);
	let host = request.header('Host') ?? local;

	if (index(local, ':') >= 0)
		local = `[${local}]`;

	return request.reply({
		'Status': '302 Found',
		'Location': `http://${local}${PORTAL_PATH}?redir=${url_encode(`http://${host}${uri}`)}`,
		'Content-Type': 'text/html',
		'Cache-Control': 'no-store',
		'Connection': 'close'
	}, '');
}

/**
 * Identifies the client of a request and reads its session from uspot.
 *
 * @param {object} request - uwsd request
 * @returns {object|null} `{ mac, ip, connected, sessionid }`, null when the
 *   client has no MAC address or uspot does not serve the portal
 */
function client_context(request) {
	let info = request.info();
	let ip = address_plain(info.peer_address);
	let mac = spot_call('uspotfilter', 'peer_lookup', { ip })?.mac ?? arp_lookup(ip, info.local_device);

	if (!mac)
		return null;
	if (!spot_call('uspot', 'state_get', { uspot: USPOT })?.[USPOT])
		return null;

	let session = spot_call('uspot', 'client_get', { uspot: USPOT, address: mac });
	if (!session)
		return null;

	return { mac, ip, connected: length(session) > 0, sessionid: session.sessionid };
}

/**
 * Authenticates a client and opens the firewall for it. uspot accepts a
 * click-to-continue client as it is, and asks the RADIUS server about a
 * user name and a password.
 *
 * @param {object} client - Client context
 * @param {object} credentials - `{ username, password }`, empty for
 *   click-to-continue
 * @returns {boolean} True when the client has access
 */
function client_accept(client, credentials) {
	let auth = spot_call('uspot', 'client_auth', {
		uspot: USPOT,
		address: client.mac,
		client_ip: client.ip,
		...credentials
	});

	if (!+auth?.['access-accept'])
		return false;

	// client_enable answers with a status alone. ubus.error() keeps the
	// error of an earlier call until it is read, so read it first.
	ubus.error();
	spot_call('uspot', 'client_enable', { uspot: USPOT, address: client.mac });

	return !ubus.error();
}

/**
 * Serves the click-to-continue page to a client without a session.
 *
 * @param {object} request - uwsd request
 * @param {object} client - Client context
 * @param {object} form - Query or form values
 * @returns {*} Result of the reply
 */
function click_serve(request, client, form) {
	if (form.action != 'click' || form.accept_terms != 'clicked')
		return click_reply(request, form);
	if (!client_accept(client, {}))
		return unavailable_reply(request);

	return connected_reply(request, form);
}

/**
 * Serves the login page to a client without a session. A login that the
 * server refuses, or does not answer, shows the form again.
 *
 * @param {object} request - uwsd request
 * @param {object} client - Client context
 * @param {object} form - Query or form values
 * @returns {*} Result of the reply
 */
function login_serve(request, client, form) {
	if (form.action != 'radius')
		return login_reply(request, form);
	if (!form.username || !form.password)
		return login_reply(request, form);
	if (!client_accept(client, { username: form.username, password: form.password }))
		return login_reply(request, form);

	return connected_reply(request, form);
}

/**
 * Serves the portal page for a GET or a completed POST.
 *
 * @param {object} request - uwsd request
 * @param {object} form - Query or form values
 * @returns {*} Result of the reply
 */
function portal_serve(request, form) {
	let client = client_context(request);

	if (!client)
		return unavailable_reply(request);
	if (client.connected)
		return connected_reply(request, form);

	switch (cursor().get('uspot', USPOT, 'auth_mode')) {
	case 'click-to-continue':
		return click_serve(request, client, form);
	case 'radius':
		return login_serve(request, client, form);
	}

	return unavailable_reply(request);
}

/**
 * uwsd entry point for the request line and headers. A POST gets its
 * answer in onBody().
 *
 * @param {object} request - uwsd request
 * @param {string} method - HTTP method
 * @param {string} uri - Request URI
 * @returns {*} Result of the reply, or null while the body is pending
 */
export function onRequest(request, method, uri) {
	let parts = split(uri, '?', 2);

	if (rtrim(parts[0], '/') != PORTAL_PATH)
		return portal_redirect(request, uri);

	if (method == 'POST') {
		let size = int(request.header('Content-Length') ?? 0);

		if (size > BODY_MAX)
			return page_reply(request, '413 Payload Too Large', 'Request too large', '');

		request.data({ body: '', size });
		return;
	}

	return portal_serve(request, form_parse(parts[1]));
};

/**
 * uwsd entry point for the body of a POST; an empty chunk ends the body.
 *
 * @param {object} request - uwsd request
 * @param {string} data - Body chunk
 * @returns {*} Result of the reply, or null while the body is incomplete
 */
export function onBody(request, data) {
	let ctx = request.data();

	if (!ctx)
		return;

	if (length(data)) {
		ctx.body += data;
		if (length(ctx.body) > BODY_MAX) {
			request.data(null);
			return page_reply(request, '413 Payload Too Large', 'Request too large', '');
		}
		if (ctx.size <= 0 || length(ctx.body) < ctx.size)
			return;
	}

	request.data(null);

	return portal_serve(request, form_parse(ctx.body));
};
