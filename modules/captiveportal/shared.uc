'use strict';

// Included by handler.uc and render.uc with `{ captiveportal }` as the
// scope: the check of an AllowedList item, which the set handler applies
// and the render sorts the items by.

/**
 * Returns the address family of an AllowedList item.
 *
 * @param {string} item - IP address, or IP prefix in CIDR notation
 * @returns {number|null} 4 or 6, null for anything else, a host name for
 *   example
 */
function allowed_family(item) {
	let parts = split(item, '/', 2);
	let bytes = iptoarr(parts[0]);

	if (!bytes)
		return null;

	let family = (length(bytes) == 4) ? 4 : 6;

	if (length(parts) == 1)
		return family;
	if (!match(parts[1], /^[0-9]+$/) || int(parts[1]) > length(bytes) * 8)
		return null;

	return family;
}

captiveportal.allowed_family = allowed_family;
