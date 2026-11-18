/* SPDX-License-Identifier: GPL-2.0-only */
/* Copyright (C) 2026 John Crispin <john@phrozen.org> */

#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <syslog.h>
#include <unistd.h>

#include <libubox/ulog.h>
#include <libubox/uloop.h>

#include "filter.h"
#include "frame.h"
#include "msg.h"
#include "output.h"
#include "template.h"

static int failures;

#define CHECK(_cond) do {							\
	if (!(_cond)) {								\
		fprintf(stderr, "%s:%d: check failed: %s\n",			\
			__FILE__, __LINE__, #_cond);				\
		failures++;							\
	}									\
} while (0)

#define CHECK_STR(_a, _b) do {							\
	if (strcmp((_a), (_b))) {						\
		fprintf(stderr, "%s:%d: \"%s\" != \"%s\"\n",			\
			__FILE__, __LINE__, (_a), (_b));			\
		failures++;							\
	}									\
} while (0)

static struct log_msg msg;

static void
frame_parse(const char *frame, int default_pri)
{
	memset(&msg, 0, sizeof(msg));
	msg_from_frame(&msg, frame, strlen(frame), default_pri, "192.0.2.7", 1791786791);
}

static void
test_local(void)
{
	msg_from_local(&msg, 30, false, 1760000000, "dnsmasq[123]: query A x", "dut");
	CHECK_STR(msg.program, "dnsmasq");
	CHECK_STR(msg.pid, "123");
	CHECK_STR(msg.text, "query A x");
	CHECK_STR(msg.host, "dut");

	msg_from_local(&msg, 30, false, 1760000000, "netifd: Interface 'wan' is up", "dut");
	CHECK_STR(msg.program, "netifd");
	CHECK_STR(msg.pid, "");
	CHECK_STR(msg.text, "Interface 'wan' is up");

	msg_from_local(&msg, 30, false, 1760000000, "no tag here: at all", "dut");
	CHECK_STR(msg.program, "");
	CHECK_STR(msg.text, "no tag here: at all");

	msg_from_local(&msg, 6, true, 1760000000, "[ 12.345] eth0: link up", "dut");
	CHECK_STR(msg.program, "kernel");
	CHECK_STR(msg.text, "[ 12.345] eth0: link up");
	CHECK(msg.kernel);
}

static void
test_frames(void)
{
	frame_parse("<14>Oct 12 06:32:11 slot-1-dut tpltest: MARKER one\n", 13);
	CHECK(msg.pri == 14);
	CHECK_STR(msg.host, "slot-1-dut");
	CHECK_STR(msg.program, "tpltest");
	CHECK_STR(msg.text, "MARKER one");

	frame_parse("<38>Oct  2 06:32:11 sshd[42]: no host field", 13);
	CHECK_STR(msg.host, "192.0.2.7");
	CHECK_STR(msg.program, "sshd");
	CHECK_STR(msg.pid, "42");
	CHECK_STR(msg.text, "no host field");

	frame_parse("<14>1 2026-10-12T06:32:11.123456Z h5 rfctest 4711 - - RFC5424MARKER", 13);
	CHECK(msg.pri == 14);
	CHECK_STR(msg.host, "h5");
	CHECK_STR(msg.program, "rfctest");
	CHECK_STR(msg.pid, "4711");
	CHECK_STR(msg.text, "RFC5424MARKER");
	CHECK(msg.time == 1791786731);

	frame_parse("<14>1 2026-10-12T08:32:11+02:00 h5 app - id [a b=\"c\\]\"][d] \xef\xbb\xbftext", 13);
	CHECK_STR(msg.program, "app");
	CHECK_STR(msg.pid, "");
	CHECK_STR(msg.text, "text");
	CHECK(msg.time == 1791786731);

	frame_parse("plain text without header\r\n", 85);
	CHECK(msg.pri == 85);
	CHECK_STR(msg.host, "192.0.2.7");
	CHECK_STR(msg.text, "plain text without header");

	frame_parse("<999>bad pri", 13);
	CHECK(msg.pri == 13);
	CHECK_STR(msg.text, "<999>bad pri");
}

static void
test_framing(void)
{
	const char *f;
	size_t len, used;

	used = frame_next("<13>one\n<13>two", 15, false, &f, &len);
	CHECK(used == 8 && len == 7 && !strncmp(f, "<13>one", 7));
	CHECK(frame_next("<13>two", 7, false, &f, &len) == 0);
	CHECK(frame_next("<13>two", 7, true, &f, &len) == 7 && len == 7);

	used = frame_next("7 <13>abc8 <13>abcd", 19, false, &f, &len);
	CHECK(used == 9 && len == 7 && !strncmp(f, "<13>abc", 7));
	CHECK(frame_next("8 <13>abc", 9, false, &f, &len) == 0);
	CHECK(frame_next("12", 2, false, &f, &len) == 0);
}

static void
test_templates(void)
{
	char out[LINE_MAX_SIZE];

	setenv("TZ", "UTC", 1);
	tzset();

	frame_parse("<14>Oct 12 06:32:11 dut tpltest: say \"hi\" \\o/", 13);

	template_render("<$PRI>$ISODATE $HOST ubbftest:$MSGHDR$MSG", false, &msg, out, sizeof(out));
	CHECK_STR(out, "<14>2026-10-12T06:32:11+00:00 dut ubbftest:tpltest: say \"hi\" \\o/");

	template_render("${FACILITY}.${LEVEL} $MSG", true, &msg, out, sizeof(out));
	CHECK_STR(out, "user.info say \\\"hi\\\" \\\\o/");

	template_render("$UNKNOWN costs $5 ${NOPE", false, &msg, out, sizeof(out));
	CHECK_STR(out, "$UNKNOWN costs $5 ${NOPE");

	format_rfc3164(&msg, out, sizeof(out));
	CHECK_STR(out, "<14>Oct 12 06:32:11 dut tpltest: say \"hi\" \\o/");

	format_rfc5424(&msg, out, sizeof(out));
	CHECK_STR(out, "<14>1 2026-10-12T06:32:11+00:00 dut tpltest - - - say \"hi\" \\o/");

	format_file(&msg, out, sizeof(out));
	CHECK_STR(out, "Oct 12 06:32:11 dut tpltest: say \"hi\" \\o/");

	frame_parse("<13>Oct  2 06:32:11 dut x", 13);
	format_rfc3164(&msg, out, sizeof(out));
	CHECK_STR(out, "<13>Oct  2 06:32:11 dut x");
}

static void
test_filters(void)
{
	struct log_filter auth, err, block, stop, bad;
	struct log_filter *chain[3];

	/* facility auth (4), severities emerg..err */
	filter_init(&auth, 1, 1u << 4, 0x0f, NULL, FILTER_LOG);
	filter_init(&err, 2, 0, 0x0f, NULL, FILTER_LOG);
	filter_init(&block, 3, 0, FILTER_SEVERITIES_ALL, "^noise", FILTER_BLOCK);
	filter_init(&stop, 4, 0, FILTER_SEVERITIES_ALL, "STOPME", FILTER_STOP);
	CHECK(filter_init(&bad, 5, 0, FILTER_SEVERITIES_ALL, "(", FILTER_LOG) == -1);

	frame_parse("<35>Oct 12 06:32:11 dut sshd: auth error", 13);
	CHECK(filter_match(&auth, &msg));
	frame_parse("<36>Oct 12 06:32:11 dut sshd: auth warning", 13);
	CHECK(!filter_match(&auth, &msg));
	frame_parse("<11>Oct 12 06:32:11 dut x: user error", 13);
	CHECK(!filter_match(&auth, &msg));
	CHECK(filter_match(&err, &msg));
	CHECK(!filter_match(&bad, &msg));

	chain[0] = &err;
	chain[1] = &block;
	chain[2] = &stop;

	frame_parse("<11>Oct 12 06:32:11 dut x: fine", 13);
	CHECK(filter_chain_eval(chain, 3, &msg) == FILTER_DELIVER);
	frame_parse("<11>Oct 12 06:32:11 dut x: noise here", 13);
	CHECK(filter_chain_eval(chain, 3, &msg) == FILTER_SKIP);
	frame_parse("<14>Oct 12 06:32:11 dut x: info", 13);
	CHECK(filter_chain_eval(chain, 3, &msg) == FILTER_SKIP);
	frame_parse("<14>Oct 12 06:32:11 dut x: STOPME", 13);
	CHECK(filter_chain_eval(chain, 3, &msg) == FILTER_HALT);
	CHECK(filter_chain_eval(NULL, 0, &msg) == FILTER_DELIVER);

	filter_free(&auth);
	filter_free(&err);
	filter_free(&block);
	filter_free(&stop);
	filter_free(&bad);
}

static void
test_invalid_pattern(void)
{
	struct log_filter log, block, stop, block_auth;

	CHECK(filter_init(&log, 1, 0, FILTER_SEVERITIES_ALL, "(", FILTER_LOG) == -1);
	CHECK(filter_init(&block, 2, 0, FILTER_SEVERITIES_ALL, "(", FILTER_BLOCK) == -1);
	CHECK(filter_init(&stop, 3, 0, FILTER_SEVERITIES_ALL, "(", FILTER_STOP) == -1);
	CHECK(filter_init(&block_auth, 4, 1u << 4, FILTER_SEVERITIES_ALL, "(", FILTER_BLOCK) == -1);

	frame_parse("<11>Oct 12 06:32:11 dut x: secret", 13);
	CHECK(!filter_match(&log, &msg));
	CHECK(filter_match(&block, &msg));
	CHECK(filter_match(&stop, &msg));
	CHECK(!filter_match(&block_auth, &msg));

	filter_free(&log);
	filter_free(&block);
	filter_free(&stop);
	filter_free(&block_auth);
}

static void
test_control_chars(void)
{
	frame_parse("<13>Oct 12 06:32:11 dut x: one\n<13>Oct 12 06:32:11 forged y: two", 13);
	CHECK_STR(msg.host, "dut");
	CHECK_STR(msg.text, "one#012<13>Oct 12 06:32:11 forged y: two");

	frame_parse("<13>Oct 12 06:32:11 dut x: a\tb\x1b[31mc\x7f", 13);
	CHECK_STR(msg.text, "a#011b#033[31mc#177");

	frame_parse("<13>Oct 12 06:32:11 dut x: line\r\n", 13);
	CHECK_STR(msg.text, "line");

	msg_from_local(&msg, 30, false, 1760000000, "app: multi\nline", "dut");
	CHECK_STR(msg.text, "multi#012line");

	frame_parse("<13>Oct 12 06:32:11 dut x: \xc3\xbc", 13);
	CHECK_STR(msg.text, "\xc3\xbc");
}

#define QUEUE_LINES	1000
#define QUEUE_BYTES	(256 * 1024)
#define UDP_SNDBUF	(2 * 32768)

static int send_budget = -1;
static int send_errno;
static int send_calls;

static void
send_fail_set(int budget, int err)
{
	send_budget = budget;
	send_errno = err;
}

/* The send buffer of a socket on 127.0.0.1 never fills, so output.c sends
 * through this stand-in: after send_budget sends (-1: no limit) each call
 * fails with send_errno. */
ssize_t
send(int fd, const void *buf, size_t len, int flags)
{
	send_calls++;

	if (!send_budget) {
		errno = send_errno;
		return -1;
	}

	if (send_budget > 0)
		send_budget--;

	return sendto(fd, buf, len, flags, NULL, 0);
}

static int
sink_bind(int type, int port)
{
	struct sockaddr_in sin = {
		.sin_family = AF_INET,
		.sin_addr.s_addr = htonl(INADDR_LOOPBACK),
		.sin_port = htons(port),
	};
	int fd;

	fd = socket(AF_INET, type | SOCK_CLOEXEC, 0);

	if (fd < 0)
		return -1;

	if (bind(fd, (struct sockaddr *)&sin, sizeof(sin))) {
		close(fd);
		return -1;
	}

	return fd;
}

static int
sink_open(int type, int *port)
{
	struct sockaddr_in sin;
	socklen_t len = sizeof(sin);
	int fd;

	fd = sink_bind(type, 0);

	if (fd < 0)
		return -1;

	if (getsockname(fd, (struct sockaddr *)&sin, &len)) {
		close(fd);
		return -1;
	}

	*port = ntohs(sin.sin_port);

	return fd;
}

static int
udp_sink_read(int fd, int first)
{
	char buf[64], want[64];
	int i = first;
	ssize_t n;

	while ((n = recv(fd, buf, sizeof(buf) - 1, MSG_DONTWAIT)) >= 0) {
		buf[n] = 0;
		snprintf(want, sizeof(want), "line %d", i++);
		CHECK_STR(buf, want);
	}

	return i - first;
}

static struct output *
udp_output_get(int port)
{
	output_mark_unused();

	return output_get(OUTPUT_UDP, NULL, "127.0.0.1", port, NULL, NULL, false);
}

static void
lines_write(struct output *o, int first, int count)
{
	char line[32];
	int i;

	for (i = first; i < first + count; i++)
		output_write(o, line, snprintf(line, sizeof(line), "line %d", i));
}

static int
status_queued(struct output *o)
{
	static const struct blobmsg_policy policy = { "queued", BLOBMSG_TYPE_INT32 };
	struct blob_buf b = { 0 };
	struct blob_attr *queued;
	int ret = -1;

	blob_buf_init(&b, 0);
	output_status_add(o, &b, "remote");
	blobmsg_parse_attr(&policy, 1, &queued, blob_data(b.head));

	if (queued)
		ret = blobmsg_get_u32(queued);

	blob_buf_free(&b);

	return ret;
}

static void
test_udp_queue(void)
{
	struct output *o;
	int fd, port;

	fd = sink_open(SOCK_DGRAM, &port);
	CHECK(fd >= 0);

	if (fd < 0)
		return;

	o = udp_output_get(port);
	lines_write(o, 0, 100);
	CHECK(o->state == OUTPUT_CONNECTING);
	CHECK(status_queued(o) == 100);
	CHECK(o->sent == 0 && o->dropped == 0);
	CHECK(udp_sink_read(fd, 0) == 0);

	output_sweep();
	CHECK(o->state == OUTPUT_CONNECTED);
	lines_write(o, 100, 1);
	CHECK(status_queued(o) == 0);
	CHECK(o->sent == 101 && o->dropped == 0);
	CHECK(udp_sink_read(fd, 0) == 101);

	output_free_all();
	close(fd);
}

static void
test_udp_queue_cap(void)
{
	char line[1000];
	struct output *o;
	int fd, port, i;

	fd = sink_open(SOCK_DGRAM, &port);
	CHECK(fd >= 0);

	if (fd < 0)
		return;

	o = udp_output_get(port);
	lines_write(o, 0, QUEUE_LINES + 1);
	CHECK(o->queue_lines == QUEUE_LINES && o->dropped == 1);

	output_sweep();
	CHECK(o->sent == QUEUE_LINES && o->dropped == 1);
	/* The receive buffer can hold fewer datagrams than the queue. */
	CHECK(udp_sink_read(fd, 1) > 0);
	output_free_all();

	o = udp_output_get(port);
	memset(line, 'x', sizeof(line));

	for (i = 0; i < 300; i++)
		output_write(o, line, sizeof(line));

	CHECK(o->queue_lines == QUEUE_BYTES / sizeof(line));
	CHECK(o->dropped == 300 - QUEUE_BYTES / sizeof(line));
	output_free_all();
	close(fd);
}

static void
test_udp_send_full(void)
{
	struct output *o;
	int fd, port, calls;

	fd = sink_open(SOCK_DGRAM, &port);
	CHECK(fd >= 0);

	if (fd < 0)
		return;

	o = udp_output_get(port);
	lines_write(o, 0, 100);
	send_fail_set(10, EAGAIN);
	output_sweep();
	CHECK(o->state == OUTPUT_CONNECTED);
	CHECK(o->sent == 10 && o->dropped == 0);
	CHECK(status_queued(o) == 90);
	CHECK(!o->error[0]);
	CHECK(o->send_fd.registered);
	CHECK(udp_sink_read(fd, 0) == 10);

	calls = send_calls;
	lines_write(o, 100, 1);
	CHECK(send_calls == calls);
	CHECK(status_queued(o) == 91);
	CHECK(o->sent == 10 && o->dropped == 0);
	CHECK(udp_sink_read(fd, 10) == 0);

	send_fail_set(5, EAGAIN);
	uloop_run_timeout(100);
	CHECK(o->sent == 15 && o->dropped == 0);
	CHECK(status_queued(o) == 86);
	CHECK(o->send_fd.registered);
	CHECK(udp_sink_read(fd, 10) == 5);

	/* The socket gives no second write event; the kernel gives one when its
	 * send buffer drains, and a new registration stands in for it. */
	send_fail_set(-1, 0);
	uloop_fd_add(&o->send_fd, o->send_fd.flags);
	uloop_run_timeout(100);
	CHECK(o->sent == 101 && o->dropped == 0);
	CHECK(status_queued(o) == 0);
	CHECK(!o->send_fd.registered);
	CHECK(!o->error[0]);
	CHECK(udp_sink_read(fd, 15) == 86);

	send_fail_set(0, EAGAIN);
	lines_write(o, 101, 1);
	CHECK(o->sent == 101 && o->dropped == 0);
	CHECK(status_queued(o) == 1);
	CHECK(o->send_fd.registered);
	CHECK(!o->error[0]);

	send_fail_set(-1, 0);
	uloop_run_timeout(100);
	CHECK(o->sent == 102 && o->dropped == 0);
	CHECK(status_queued(o) == 0);
	CHECK(!o->send_fd.registered);
	CHECK(udp_sink_read(fd, 101) == 1);

	output_free_all();
	close(fd);
}

static void
test_udp_send_full_cap(void)
{
	struct output *o;
	int fd, port, calls;

	fd = sink_open(SOCK_DGRAM, &port);
	CHECK(fd >= 0);

	if (fd < 0)
		return;

	o = udp_output_get(port);
	output_sweep();
	CHECK(o->state == OUTPUT_CONNECTED);

	send_fail_set(0, EAGAIN);
	calls = send_calls;
	lines_write(o, 0, QUEUE_LINES + 5);
	CHECK(send_calls == calls + 1);
	CHECK(o->queue_lines == QUEUE_LINES);
	CHECK(o->sent == 0 && o->dropped == 5);

	send_fail_set(-1, 0);
	uloop_run_timeout(100);
	CHECK(o->sent == QUEUE_LINES && o->dropped == 5);
	CHECK(o->queue_lines == 0);
	CHECK(!o->send_fd.registered);
	/* The receive buffer can hold fewer datagrams than the queue. */
	CHECK(udp_sink_read(fd, 5) > 0);

	output_free_all();
	close(fd);
}

static void
udp_send_error_check(int fd, int port, int err)
{
	struct output *o;
	char want[128];

	o = udp_output_get(port);
	lines_write(o, 0, 5);
	send_fail_set(2, err);
	output_sweep();
	CHECK(o->sent == 2 && o->dropped == 3);
	CHECK(status_queued(o) == 0);
	CHECK(!o->send_fd.registered);
	snprintf(want, sizeof(want), "send: %s", strerror(err));
	CHECK_STR(o->error, want);
	CHECK(udp_sink_read(fd, 0) == 2);

	lines_write(o, 5, 1);
	CHECK(o->sent == 2 && o->dropped == 4);
	CHECK(status_queued(o) == 0);
	CHECK(!o->send_fd.registered);

	send_fail_set(-1, 0);
	lines_write(o, 6, 1);
	CHECK(o->sent == 3 && o->dropped == 4);
	CHECK(udp_sink_read(fd, 6) == 1);

	output_free_all();
}

static void
test_udp_send_error(void)
{
	int fd, port;

	fd = sink_open(SOCK_DGRAM, &port);
	CHECK(fd >= 0);

	if (fd < 0)
		return;

	udp_send_error_check(fd, port, ENOBUFS);
	udp_send_error_check(fd, port, EPERM);
	close(fd);
}

/* The global ICMP rate limit can drop the port unreachable of one probe. */
static bool
udp_error_wait(struct output *o)
{
	struct pollfd pfd = { .fd = o->fd };
	int i;

	for (i = 0; i < 10; i++) {
		lines_write(o, 1000 + i, 1);

		if (poll(&pfd, 1, 100) == 1 && (pfd.revents & POLLERR))
			return true;
	}

	return false;
}

static void
test_udp_send_error_event(void)
{
	uint64_t sent, dropped;
	struct output *o;
	char want[128];
	int fd, port;

	fd = sink_open(SOCK_DGRAM, &port);
	CHECK(fd >= 0);

	if (fd < 0)
		return;

	o = udp_output_get(port);
	output_sweep();
	close(fd);
	CHECK(udp_error_wait(o));
	sent = o->sent;
	dropped = o->dropped;

	fd = sink_bind(SOCK_DGRAM, port);
	CHECK(fd >= 0);
	send_fail_set(0, EAGAIN);
	lines_write(o, 0, 3);
	CHECK(status_queued(o) == 3);
	CHECK(o->send_fd.registered);

	send_fail_set(-1, 0);
	uloop_run_timeout(100);
	CHECK(o->sent == sent + 2 && o->dropped == dropped + 1);
	snprintf(want, sizeof(want), "send: %s", strerror(ECONNREFUSED));
	CHECK_STR(o->error, want);
	CHECK(status_queued(o) == 0);
	CHECK(!o->send_fd.registered);
	CHECK(udp_sink_read(fd, 1) == 2);

	output_free_all();
	close(fd);
}

static void
test_udp_sndbuf(void)
{
	socklen_t len = sizeof(int);
	struct output *o;
	int fd, port, size = 0;

	fd = sink_open(SOCK_DGRAM, &port);
	CHECK(fd >= 0);

	if (fd < 0)
		return;

	o = udp_output_get(port);
	output_sweep();
	CHECK(o->state == OUTPUT_CONNECTED);
	CHECK(!getsockopt(o->fd, SOL_SOCKET, SO_SNDBUF, &size, &len));
	CHECK(size == UDP_SNDBUF);

	output_free_all();
	close(fd);
}

static struct {
	struct uloop_fd fd;
	int wfd;
	struct uloop_fd *watch;
	bool ran;
} reload;

/* epoll_wait() gives the ready fds in the order they became ready, so the
 * reload pipe, readable before the output starts, runs first in the batch. */
static void
reload_cb(struct uloop_fd *fd, unsigned int events)
{
	char c;

	CHECK(read(fd->fd, &c, 1) == 1);
	CHECK(reload.watch->registered);
	reload.ran = true;

	/* uloop dropped the registration and keeps its event for the batch. */
	if (!reload.watch->registered)
		return;

	output_mark_unused();
	output_sweep();
}

static bool
reload_start(void)
{
	int p[2];

	reload.ran = false;
	reload.fd.fd = reload.wfd = -1;

	if (pipe(p))
		return false;

	reload.fd.fd = p[0];
	reload.fd.cb = reload_cb;
	reload.wfd = p[1];

	return write(p[1], "r", 1) == 1 && !uloop_fd_add(&reload.fd, ULOOP_READ);
}

static void
reload_stop(void)
{
	uloop_fd_delete(&reload.fd);
	close(reload.fd.fd);
	close(reload.wfd);
}

static bool
fd_error_wait(int fd)
{
	struct pollfd pfd = { .fd = fd };

	return poll(&pfd, 1, 5000) == 1 && (pfd.revents & (POLLHUP | POLLERR));
}

/* A call of uloop_run_timeout() with a timeout runs at most one fd event. */
static void
events_run(void)
{
	int i;

	for (i = 0; i < 10; i++)
		uloop_run_timeout(10);
}

/* The reload frees the output in the epoll batch that holds the error event
 * of fd. */
static void
reload_race_check(struct uloop_fd *fd)
{
	CHECK(fd->registered);
	CHECK(fd_error_wait(fd->fd));
	reload.watch = fd;
	events_run();
	CHECK(reload.ran);
}

static struct output *
tcp_output_get(const char *host, int port)
{
	output_mark_unused();

	return output_get(OUTPUT_TCP, NULL, host, port, NULL, NULL, false);
}

static void
test_resolve_event(void)
{
	struct output *o;
	int fd, port;

	fd = sink_open(SOCK_STREAM, &port);
	CHECK(fd >= 0);

	if (fd < 0)
		return;

	o = tcp_output_get("localhost", port);
	output_sweep();
	CHECK(o->resolve_fd.registered);
	CHECK(fd_error_wait(o->resolve_fd.fd));
	events_run();
	CHECK(!o->resolve_fd.registered && o->resolve_fd.fd < 0);
	CHECK(!o->resolver.pending);
	output_free_all();

	CHECK(reload_start());
	o = tcp_output_get("localhost", port);
	output_sweep();
	reload_race_check(&o->resolve_fd);
	output_free_all();
	reload_stop();
	close(fd);
}

static void
test_connect_event(void)
{
	struct output *o;
	char want[128];
	int fd, port;

	fd = sink_open(SOCK_STREAM, &port);
	CHECK(fd >= 0);

	if (fd < 0)
		return;

	o = tcp_output_get("127.0.0.1", port);
	output_sweep();
	CHECK(o->connect_fd.registered);
	CHECK(fd_error_wait(o->connect_fd.fd));
	events_run();
	CHECK(o->state == OUTPUT_UNREACHABLE);
	snprintf(want, sizeof(want), "connect: %s", strerror(ECONNREFUSED));
	CHECK_STR(o->error, want);
	output_free_all();

	CHECK(reload_start());
	o = tcp_output_get("127.0.0.1", port);
	output_sweep();
	reload_race_check(&o->connect_fd);
	output_free_all();
	reload_stop();
	close(fd);
}

int
main(void)
{
	ulog_open(ULOG_STDIO, LOG_DAEMON, "ubbf-logd-test");
	uloop_init();

	test_local();
	test_frames();
	test_framing();
	test_templates();
	test_filters();
	test_invalid_pattern();
	test_control_chars();
	test_udp_queue();
	test_udp_queue_cap();
	test_udp_send_full();
	test_udp_send_full_cap();
	test_udp_send_error();
	test_udp_send_error_event();
	test_udp_sndbuf();
	test_resolve_event();
	test_connect_event();

	uloop_done();

	if (failures) {
		fprintf(stderr, "%d checks failed\n", failures);
		return 1;
	}

	printf("all checks passed\n");

	return 0;
}
