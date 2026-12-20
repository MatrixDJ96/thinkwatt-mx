#!/usr/bin/env python3
"""Decode EFI dependency-expression (depex) files into their opcodes, one per line.

Usage: parse_depex.py FILE...
"""
import sys
import uuid

KNOWN = {
    "18a3c6dc-5eea-48c8-a1c1-b53389f98999": "EFI_SMM_SW_DISPATCH2_PROTOCOL",
    "e541b773-dd11-420c-b026-df993653f8bf": "EFI_SMM_SW_DISPATCH_PROTOCOL (legacy)",
    "f4ccbfb7-f6e0-47fd-9dd4-10a8f150c191": "EFI_SMM_BASE2_PROTOCOL",
    "eb346b97-975f-4a9f-8b22-f8e92bb3d569": "EFI_SMM_CPU_PROTOCOL",
}

PUSH = 0x02
END = 0x08

# The opcodes without an operand; PUSH carries a 16-byte GUID.
OPCODES = {0x03: "AND", 0x04: "OR", 0x05: "NOT", 0x06: "TRUE", 0x07: "FALSE", END: "END",
           0x09: "SOR"}


def parse(path):
    with open(path, "rb") as f:
        data = f.read()

    i = 0
    guids = []
    ops = []

    while i < len(data):
        op = data[i]

        if op == PUSH:
            g = str(uuid.UUID(bytes_le=data[i + 1:i + 17]))
            guids.append(g)
            ops.append(f"PUSH {g} ({KNOWN.get(g, 'unknown')})")
            i += 17
            continue

        ops.append(OPCODES.get(op, f"??0x{op:02x}"))
        i += 1

        if op == END:
            break

    return guids, ops


if __name__ == "__main__":
    for path in sys.argv[1:]:
        guids, ops = parse(path)
        print(f"== {path} ==")
        for o in ops:
            print(" ", o)
