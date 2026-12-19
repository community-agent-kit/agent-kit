#!/usr/bin/env python3
"""kit-egress: HTTP(S)-прокси только для CONNECT, список хостов и масок доменов, порт 443.

Содержимое туннелей не вскрывается. Переменные окружения:
  EGRESS_ALLOW        файл со списком (по одному в строке, # — комментарий): точное имя (opencode.ai) или маска
                      «*.домен» (*.google.com — любые поддомены google.com, но не сам google.com; домен — не меньше двух меток)
  EGRESS_MODE         enforce (по умолчанию) или log (пропускает только хосты вне списка на порт 443 и отмечает
                      их would-deny; IP-литералы, чужие порты, неразборчивые адреса, имена без точки, localhost,
                      *.internal, *.local и имена, разрешающиеся в непубличные адреса, отвергаются и в log)
  EGRESS_TEST_ALLOW_PRIVATE  только для тестов: 1 отключает проверку адреса после разрешения имени
  EGRESS_MAX_UP_MB    порог отправленного наружу объёма для этого запуска прокси (0 или пусто — без порога); на прогон из нескольких кругов run.sh передаёт каждому кругу остаток (см. egress_round_left в lib/runner.sh)
  EGRESS_LISTEN       адрес:порт, по умолчанию 0.0.0.0:3128
Журнал: JSON по строке в stdout; в строке event=deny поле cause: over_limit (reason over-limit) или not_allowed (остальное). При завершении (SIGTERM/SIGINT) — строка event=summary.
Код выхода: 0; 3 — порог отправленного превышен; 2 — ошибка запуска.
"""
import asyncio
import ipaddress
import json
import os
import re
import signal
import socket
import sys
import time

ALLOWED_PORT = 443
HOST_RE = re.compile(r"^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$")
MAX_HEADER = 8192
CONNECT_TIMEOUT = 10
IDLE_TIMEOUT = 300
MAX_CONNS = 64


def load_allow(text):
    """Разбирает список: точные имена и маски «*.домен» в нижнем регистре. ValueError на недопустимую строку.

    Маска допускается только целиком слева («*.» + домен не меньше чем из двух меток): «*», «*.com», «a*.b.com»,
    «a.*.com» — отказ. Маски хранятся в том же множестве с префиксом «*.»."""
    hosts = set()
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        name = line[2:] if line.startswith("*.") else line
        if line != line.lower() or not HOST_RE.match(name) or "." not in name:
            raise ValueError("недопустимая строка списка: %r" % raw)
        hosts.add(line)
    return hosts


def host_allowed(host, allow):
    """Точное имя из списка или поддомен (любой глубины) домена маски «*.домен»; сам домен маска не открывает."""
    if host in allow:
        return True
    parts = host.split(".")
    return any("*." + ".".join(parts[i:]) in allow for i in range(1, len(parts) - 1))


def parse_authority(authority):
    """host:port из строки CONNECT -> (host, port) с нормализацией; None, если разобрать нельзя."""
    if authority.startswith("["):
        return None  # IPv6-литерал
    if authority.count(":") != 1:
        return None
    host, port = authority.split(":")
    if not port.isdigit() or len(port) > 5:
        return None
    return normalize_host(host), int(port)


def normalize_host(host):
    host = host.strip().lower()
    while host.endswith("."):
        host = host[:-1]
    return host


def is_ip_literal(host):
    try:
        ipaddress.ip_address(host)
        return True
    except ValueError:
        return False


def is_internal_name(host):
    """Имя без точки, localhost, *.localhost, *.internal, *.local (в т. ч. host.docker.internal)."""
    if "." not in host:
        return True
    last = host.rsplit(".", 1)[1]
    return host == "localhost" or last in ("localhost", "internal", "local")


NAT64 = ipaddress.ip_network("64:ff9b::/96")


def check_addresses(addrs):
    """addrs — строки адресов после разрешения имени. -> (адрес для соединения, причина).
    Любой непубличный адрес (частный, loopback, link-local, CGNAT, зарезервированный, IPv4-в-IPv6) отвергает имя."""
    if not addrs:
        return None, "no-address"
    for a in addrs:
        try:
            ip = ipaddress.ip_address(a.split("%", 1)[0])
        except ValueError:
            return None, "private-address"
        if getattr(ip, "ipv4_mapped", None) is not None:
            ip = ip.ipv4_mapped
        elif ip.version == 6 and ip in NAT64:
            ip = ipaddress.IPv4Address(int(ip) & 0xFFFFFFFF)
        if not ip.is_global or ip.is_multicast:
            return None, "private-address"
    return addrs[0], ""


def decide(host, port, allow):
    """-> (разрешено, причина). Причина пуста для разрешённого."""
    if is_ip_literal(host):
        return False, "ip-literal"
    if not HOST_RE.match(host):
        return False, "bad-host"
    if is_internal_name(host):
        return False, "internal-name"
    if port != ALLOWED_PORT:
        return False, "port"
    if not host_allowed(host, allow):
        return False, "not-allowed"
    return True, ""


def blocks(mode, reason):
    """Закрывает ли прокси соединение с такой причиной отказа. В enforce — любую; в log только not-allowed
    пропускается (would-deny), остальное (ip-literal, port, bad-host, internal-name, private-address) отвергается всегда."""
    return mode == "enforce" or reason != "not-allowed"


async def resolve_public(host, port):
    """Разрешает имя и проверяет адреса. -> (адрес, причина)."""
    try:
        infos = await asyncio.wait_for(
            asyncio.get_running_loop().getaddrinfo(host, port, type=socket.SOCK_STREAM), CONNECT_TIMEOUT)
    except (OSError, asyncio.TimeoutError):
        return None, "resolve-fail"
    return check_addresses([i[4][0] for i in infos])


def deny_cause(reason):
    """Причина отказа для сводки: over_limit при исчерпанном пределе, иначе not_allowed."""
    return "over_limit" if reason == "over-limit" else "not_allowed"


class Proxy:
    def __init__(self, allow, mode, max_up_bytes, allow_private=False):
        self.allow_private = allow_private
        self.allow = allow
        self.mode = mode
        self.max_up = max_up_bytes
        self.up = 0
        self.down = 0
        self.conns = 0
        self.over = False
        self.tunnels = set()
        self.started = time.time()

    def log(self, **kw):
        kw["ts"] = round(time.time(), 3)
        print(json.dumps(kw, ensure_ascii=False, sort_keys=True), flush=True)

    def deny(self, **kw):
        self.log(event="deny", cause=deny_cause(kw.get("reason")), **kw)

    def mark_over(self):
        if not self.over:
            self.over = True
            self.log(event="over-limit", up=self.up, limit=self.max_up)
            if self.mode == "enforce":
                for w in list(self.tunnels):
                    w.close()

    async def handle(self, reader, writer):
        if self.conns >= MAX_CONNS:
            await self.reply(writer, "503 Service Unavailable")
            return
        self.conns += 1
        up_writer = None
        try:
            try:
                head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), CONNECT_TIMEOUT)
            except (asyncio.IncompleteReadError, asyncio.LimitOverrunError, asyncio.TimeoutError):
                await self.reply(writer, "400 Bad Request")
                return
            if len(head) > MAX_HEADER:
                await self.reply(writer, "431 Request Header Fields Too Large")
                return
            first = head.split(b"\r\n", 1)[0].decode("latin-1")
            parts = first.split(" ")
            if len(parts) != 3 or parts[0].upper() != "CONNECT":
                self.deny(reason="method", request=first[:80])
                await self.reply(writer, "405 Method Not Allowed", "Allow: CONNECT\r\n")
                return
            target = parse_authority(parts[1])
            if target is None:
                self.deny(reason="bad-target", target=parts[1][:80])
                await self.reply(writer, "403 Forbidden")
                return
            host, port = target
            ok, reason = decide(host, port, self.allow)
            if ok and self.over and self.mode == "enforce":
                ok, reason = False, "over-limit"
            if not ok:
                if blocks(self.mode, reason):
                    self.deny(host=host, port=port, reason=reason)
                    await self.reply(writer, "403 Forbidden")
                    return
                self.log(event="would-deny", host=host, port=port, reason=reason)
            else:
                self.log(event="allow", host=host, port=port)
            addr = host
            if not self.allow_private:
                addr, reason = await resolve_public(host, port)
                if addr is None:
                    self.deny(host=host, port=port, reason=reason)
                    await self.reply(writer, "403 Forbidden")
                    return
            try:
                u_reader, up_writer = await asyncio.wait_for(
                    asyncio.open_connection(addr, port), CONNECT_TIMEOUT)
            except (OSError, asyncio.TimeoutError) as exc:
                self.log(event="upstream-fail", host=host, port=port, error=type(exc).__name__)
                await self.reply(writer, "502 Bad Gateway")
                return
            writer.write(b"HTTP/1.1 200 Connection established\r\n\r\n")
            await writer.drain()
            self.tunnels.add(writer)
            self.tunnels.add(up_writer)
            sent = [0, 0]
            await asyncio.gather(
                self.pipe(reader, up_writer, True, sent),
                self.pipe(u_reader, writer, False, sent),
            )
            self.log(event="close", host=host, port=port, up=sent[0], down=sent[1])
        except (ConnectionError, OSError):
            pass
        finally:
            self.conns -= 1
            for w in (writer, up_writer):
                if w is not None:
                    self.tunnels.discard(w)
                    try:
                        w.close()
                    except OSError:
                        pass

    async def pipe(self, src, dst, is_up, sent):
        try:
            while True:
                data = await asyncio.wait_for(src.read(16384), IDLE_TIMEOUT)
                if not data:
                    break
                if is_up:
                    self.up += len(data)
                    sent[0] += len(data)
                else:
                    self.down += len(data)
                    sent[1] += len(data)
                if is_up and self.max_up and self.up > self.max_up:
                    self.mark_over()
                    if self.mode == "enforce":
                        break
                dst.write(data)
                await dst.drain()
        except (ConnectionError, OSError, asyncio.TimeoutError):
            pass
        finally:
            try:
                dst.close()
            except OSError:
                pass

    async def reply(self, writer, status, extra=""):
        try:
            writer.write(("HTTP/1.1 %s\r\n%sContent-Length: 0\r\nConnection: close\r\n\r\n"
                          % (status, extra)).encode("ascii"))
            await writer.drain()
        except (ConnectionError, OSError):
            pass
        finally:
            writer.close()

    def summary(self):
        self.log(event="summary", mode=self.mode, up=self.up, down=self.down,
                 over_limit=self.over, limit=self.max_up,
                 seconds=round(time.time() - self.started, 1))


async def serve(proxy, host, port):
    server = await asyncio.start_server(proxy.handle, host, port, limit=MAX_HEADER)
    proxy.log(event="listening", host=host, port=port, mode=proxy.mode, hosts=len(proxy.allow),
              allow_private=proxy.allow_private)
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, stop.set)
    await stop.wait()
    server.close()
    proxy.summary()


def main():
    mode = os.environ.get("EGRESS_MODE", "enforce")
    if mode not in ("enforce", "log"):
        print("EGRESS_MODE: enforce или log", file=sys.stderr)
        return 2
    path = os.environ.get("EGRESS_ALLOW", "")
    try:
        with open(path, encoding="utf-8") as fh:
            allow = load_allow(fh.read())
        max_mb = int(os.environ.get("EGRESS_MAX_UP_MB") or 0)
        listen = os.environ.get("EGRESS_LISTEN", "0.0.0.0:3128")
        host, port = listen.rsplit(":", 1)
        port = int(port)
    except (OSError, ValueError) as exc:
        print("ошибка запуска: %s" % exc, file=sys.stderr)
        return 2
    if mode == "enforce" and not allow:
        print("пустой список в режиме enforce", file=sys.stderr)
        return 2
    proxy = Proxy(allow, mode, max_mb * 1024 * 1024, os.environ.get("EGRESS_TEST_ALLOW_PRIVATE") == "1")
    asyncio.run(serve(proxy, host, port))
    return 3 if proxy.over else 0


if __name__ == "__main__":
    sys.exit(main())
