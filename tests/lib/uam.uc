// Stand-in for the uam module of the uspot package (src/uam.c), with the
// same results: MD5 values as upper-case hex digits.
'use strict';

import * as digest from 'digest';

/**
 * MD5 of a hex-encoded challenge and a secret, as bytes.
 *
 * @param {string} challenge - Hex digits
 * @param {string} secret - Secret
 * @returns {string} 16 bytes
 */
function challenge_digest(challenge, secret) {
	return hexdec(digest.md5(hexdec(challenge) + secret));
}

export function md5(text, secret) {
	return uc(digest.md5(text + secret));
};

export function chap_challenge(challenge, secret) {
	return uc(hexenc(challenge_digest(challenge, secret)));
};

export function password(challenge, hidden, secret) {
	let key = challenge_digest(challenge, secret);
	let bytes = hexdec(hidden);
	let clear = '';

	for (let i = 0; i < min(length(bytes), 16); i++)
		clear += chr(ord(bytes, i) ^ ord(key, i));

	return clear;
};
