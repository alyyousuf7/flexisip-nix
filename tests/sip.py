"""A SIP server and a phone, either side of Flexisip."""

import re
import socket
import sys
import time
import uuid

FLEXISIP = ("127.0.0.1", 5060)
SERVER = ("127.0.0.1", 5070)
PHONE = ("127.0.0.1", 6000)
PUSH = "pn-provider=apns;pn-prid=AABBCCDD:voip&EEFF0011:remote;pn-param=ABCD.org.example.voip&remote"


class Peer:
    def __init__(self, name, address):
        self.name = name
        self.socket = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.socket.bind(address)
        self.socket.settimeout(10)

    def send(self, *lines):
        self.socket.sendto("\r\n".join([*lines, "Content-Length: 0", "", ""]).encode(), FLEXISIP)

    def wait_for(self, pattern, call_id=None):
        while True:
            message = self.socket.recv(65535).decode()
            first = message.splitlines()[0]
            print(f"{self.name} got: {first}")
            if call_id and not re.search(rf"(?im)^(call-id|i):\s*{call_id}\s*$", message):
                continue
            if re.match(pattern, first):
                return message

    def reply(self, request, status, *extra):
        copied = [
            line + (";tag=reply" if re.match(r"(?i)(to|t):", line) and "tag=" not in line else "")
            for line in request.splitlines()
            if re.match(r"(?i)(via|v|record-route|from|f|to|t|call-id|i|cseq):", line)
        ]
        self.send(f"SIP/2.0 {status}", *copied, *extra)


def new_ids():
    return uuid.uuid4().hex, f"z9hG4bK{uuid.uuid4().hex}"


def register(server, phone):
    call_id, branch = new_ids()
    phone.send(
        "REGISTER sip:example.org SIP/2.0",
        f"Via: SIP/2.0/UDP {PHONE[0]}:{PHONE[1]};branch={branch};rport",
        "From: <sip:alice@example.org>;tag=phone",
        "To: <sip:alice@example.org>",
        f"Call-ID: {call_id}",
        f"CSeq: {int(time.time())} REGISTER",
        "Max-Forwards: 70",
        f"Contact: <sip:alice@{PHONE[0]}:{PHONE[1]};transport=udp;{PUSH}>"
        ';+sip.instance="<urn:uuid:11111111-2222-3333-4444-555555555555>"',
        "Expires: 3600",
    )
    request = server.wait_for("REGISTER ")
    contact = re.search(r"(?im)^(?:contact|m):.*$", request)[0].strip()
    assert "5060" in contact, f"the contact doesn't lead back to Flexisip: {contact}"
    server.reply(request, "200 OK", f"{contact};expires=3600")


def call(server):
    call_id, branch = new_ids()
    server.send(
        "INVITE sip:alice@example.org;doroute SIP/2.0",
        f"Via: SIP/2.0/UDP {SERVER[0]}:{SERVER[1]};branch={branch};rport",
        f"Route: <sip:{FLEXISIP[0]}:{FLEXISIP[1]};lr>",
        "From: <sip:bob@example.org>;tag=server",
        "To: <sip:alice@example.org>",
        f"Contact: <sip:bob@{SERVER[0]}:{SERVER[1]}>",
        f"Call-ID: {call_id}",
        "CSeq: 1 INVITE",
        "Max-Forwards: 70",
    )
    return call_id


def answer(server, phone, call_id):
    invite = phone.wait_for("INVITE ", call_id)
    phone.reply(invite, "200 OK", f"Contact: <sip:alice@{PHONE[0]}:{PHONE[1]}>")
    server.wait_for("SIP/2.0 200 ", call_id)


server = Peer("server", SERVER)
match sys.argv[1]:
    case "register":
        phone = Peer("phone", PHONE)
        register(server, phone)
        phone.wait_for("SIP/2.0 200 ")
    case "call":
        phone = Peer("phone", PHONE)
        answer(server, phone, call(server))
    case "call-asleep":
        call_id = call(server)
        server.wait_for("SIP/2.0 110 ", call_id)
        time.sleep(2)  # The push would wake the phone, so leave time for it.
        phone = Peer("phone", PHONE)
        register(server, phone)
        answer(server, phone, call_id)
