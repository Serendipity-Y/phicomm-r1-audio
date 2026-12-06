#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Set or query the Windows default audio output endpoint (no external dependencies).

Uses the undocumented IPolicyConfig COM interface through ctypes only, so it
needs nothing beyond a stock Python 3 on Windows. Mirrors what the Windows
Sound flyout does when you pick a device.

Usage:
    python set-default-audio.py                 # set default output to the Stream endpoint
    python set-default-audio.py <guid>          # set default output to a specific endpoint
    python set-default-audio.py <guid> --roles=0,1   # only change the given roles
    python set-default-audio.py --list          # list render endpoints with GUID + state
    python set-default-audio.py --get           # print the current default output GUID
    python set-default-audio.py --get-all       # print "role guid" for Console/Multimedia/Communications
    python set-default-audio.py --find=<text>   # print the GUID of a matching ACTIVE endpoint
    python set-default-audio.py --alt           # print another ACTIVE endpoint (for --wake)
    python set-default-audio.py --wake          # toggle Console/Multimedia away and back to wake Stream

Endpoint GUIDs appear in stream-to-speaker.log as:
    Windows' output is now {0.0.0.00000000}.{<guid>} for [Console, Multimedia]

Why this exists: Stream To Speaker 0.2.0 only starts an AirPlay session when it
OBSERVES a Windows default-output change. Started while the output is already
the Stream endpoint, it sits in "connecting" forever and never sends the RTSP
handshake. --wake moves the output away and back to trigger that event.
"""

import ctypes
import os
import sys
import winreg
from ctypes import wintypes

CLSID_POLICY_CONFIG = "{870af99c-171d-4f9e-af0d-e63df40c2bc9}"
# NOTE: the widely copied IID "...-bc95-28508e9f9f31" is wrong and yields
# E_NOINTERFACE (0x80004002) on Windows 10 22H2. This one is correct.
IID_POLICY_CONFIG = "{f8679f50-850a-41cf-9c72-430f290290c8}"

CLSID_MMDEVICE_ENUMERATOR = "{BCDE0395-E52F-467C-8E3D-C4579291692E}"
IID_IMMDEVICE_ENUMERATOR = "{A95664D2-9614-4F35-A746-DE8DB63617E6}"

# IPolicyConfig / IMMDeviceEnumerator / IMMDevice vtable slots
# (after the 3 IUnknown slots).
VTABLE_SET_DEFAULT_ENDPOINT = 13
ENUMERATOR_GET_DEFAULT_ENDPOINT = 4
DEVICE_GET_ID = 5

# EDataFlow / ERole
E_RENDER = 0
E_CONSOLE, E_MULTIMEDIA, E_COMMUNICATIONS = 0, 1, 2

# The virtual speaker Stream To Speaker installs. Auto-detected by name; set the
# R1_ENDPOINT_GUID environment variable to override it on a machine where the
# endpoint is named differently.
DEFAULT_ENDPOINT_NAME = "Stream To Speaker"
R1_ENDPOINT_GUID = os.environ.get("R1_ENDPOINT_GUID", "").strip()

ROLES = {0: "Console", 1: "Multimedia", 2: "Communications"}
# Stream To Speaker watches Console and Multimedia for output changes. The
# Communications role is left alone: a user may route game chat to a headset
# while music goes to R1.
PLAYBACK_ROLES = (E_CONSOLE, E_MULTIMEDIA)
STATE_NAMES = {1: "ACTIVE", 2: "DISABLED", 4: "NOTPRESENT", 8: "UNPLUGGED"}
# DeviceState carries undocumented high bits (0x10000001 has been seen on a
# working endpoint); only the low nibble is the documented state.

ole32 = ctypes.windll.ole32


class GUID(ctypes.Structure):
    _fields_ = [
        ("Data1", wintypes.DWORD),
        ("Data2", wintypes.WORD),
        ("Data3", wintypes.WORD),
        ("Data4", ctypes.c_ubyte * 8),
    ]


def make_guid(text):
    g = GUID()
    ole32.CLSIDFromString(ctypes.c_wchar_p(text), ctypes.byref(g))
    return g


def vtable_fn(obj, index, restype, *argtypes):
    vtable = ctypes.cast(obj, ctypes.POINTER(ctypes.POINTER(ctypes.c_void_p))).contents
    proto = ctypes.WINFUNCTYPE(restype, ctypes.c_void_p, *argtypes)
    return proto(vtable[index])


def create_policy_config():
    # CO_E_NOTINITIALIZED (0x800401F0) without this; harmless when already init'd.
    ole32.CoInitialize(None)
    clsid = make_guid(CLSID_POLICY_CONFIG)
    iid = make_guid(IID_POLICY_CONFIG)
    obj = ctypes.c_void_p()
    # CLSCTX_INPROC_SERVER = 1
    hr = ole32.CoCreateInstance(
        ctypes.byref(clsid), None, 1, ctypes.byref(iid), ctypes.byref(obj)
    )
    if hr != 0 or not obj.value:
        raise OSError(f"CoCreateInstance failed, HRESULT=0x{hr & 0xFFFFFFFF:08X}")
    return obj


def get_default_endpoint(role=E_MULTIMEDIA):
    """Return the endpoint id of the current default render device, or None.

    Reads the live Windows state instead of inferring it from the app log,
    which is stale whenever Stream To Speaker does not log an output change.
    """
    ole32.CoInitialize(None)
    clsid = make_guid(CLSID_MMDEVICE_ENUMERATOR)
    iid = make_guid(IID_IMMDEVICE_ENUMERATOR)
    enumerator = ctypes.c_void_p()
    hr = ole32.CoCreateInstance(
        ctypes.byref(clsid), None, 1, ctypes.byref(iid), ctypes.byref(enumerator)
    )
    if hr != 0 or not enumerator.value:
        return None

    device = ctypes.c_void_p()
    getter = vtable_fn(enumerator, ENUMERATOR_GET_DEFAULT_ENDPOINT, ctypes.c_long,
                       ctypes.c_int, ctypes.c_int, ctypes.POINTER(ctypes.c_void_p))
    hr = getter(enumerator, E_RENDER, role, ctypes.byref(device))
    if hr != 0 or not device.value:
        return None

    raw = ctypes.c_wchar_p()
    get_id = vtable_fn(device, DEVICE_GET_ID, ctypes.c_long,
                       ctypes.POINTER(ctypes.c_wchar_p))
    hr = get_id(device, ctypes.byref(raw))
    if hr != 0 or not raw.value:
        return None
    value = raw.value
    try:
        ole32.CoTaskMemFree(raw)
    except Exception:
        pass
    return value


def endpoint_guid(endpoint_id):
    """Extract the bare GUID from '{0.0.0.00000000}.{guid}'."""
    if not endpoint_id:
        return None
    tail = endpoint_id.rsplit(".", 1)[-1]
    return tail.strip("{}").lower()


def list_endpoints():
    base = r"SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render"
    out = []
    with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, base) as key:
        i = 0
        while True:
            try:
                guid = winreg.EnumKey(key, i)
            except OSError:
                break
            i += 1
            name = state = desc = ""
            try:
                with winreg.OpenKey(key, guid) as dev:
                    try:
                        state = winreg.QueryValueEx(dev, "DeviceState")[0]
                    except OSError:
                        pass
                with winreg.OpenKey(key, guid + r"\Properties") as props:
                    try:
                        name = winreg.QueryValueEx(
                            props, "{b3f8fa53-0004-438e-9003-51a46e139bfc},6")[0]
                    except OSError:
                        pass
                    try:
                        desc = winreg.QueryValueEx(
                            props, "{a45c254e-df1c-4efd-8020-67d146a850e0},2")[0]
                    except OSError:
                        pass
            except OSError:
                pass
            out.append((guid, name, desc, state & 0xF))
    return out


def find_active_endpoint(keyword):
    needle = keyword.lower()
    for guid, name, desc, state in list_endpoints():
        if state == 1 and needle in f"{name} {desc}".lower():
            return guid.strip("{}").lower()
    return None


def resolve_target(guid=None):
    """Explicit GUID, else the R1_ENDPOINT_GUID override, else auto-detect."""
    if guid:
        return guid.strip("{}").lower()
    if R1_ENDPOINT_GUID:
        return R1_ENDPOINT_GUID.strip("{}").lower()
    return find_active_endpoint(DEFAULT_ENDPOINT_NAME)


def set_default_endpoint(guid, roles=(0, 1, 2)):
    device_id = "{0.0.0.00000000}.{%s}" % guid.strip("{}").lower()
    obj = create_policy_config()
    setter = vtable_fn(obj, VTABLE_SET_DEFAULT_ENDPOINT, ctypes.c_long,
                       ctypes.c_wchar_p, ctypes.c_int)
    return [(role, setter(obj, device_id, role)) for role in roles]


def pick_alternate_endpoint(target_guid):
    """Any other ACTIVE render endpoint, preferring a headset."""
    endpoints = list_endpoints()
    active = [
        (guid, name, desc)
        for guid, name, desc, state in endpoints
        if state == 1 and guid.strip("{}").lower() != target_guid
    ]
    for guid, name, desc in active:
        blob = f"{name} {desc}".lower()
        if "耳机" in blob or "headphone" in blob or "headset" in blob:
            return guid.strip("{}").lower()
    if active:
        return active[0][0].strip("{}").lower()
    return None


def wake(target_guid, alt_guid=None, delay=2.0):
    import time

    if alt_guid is None:
        alt_guid = pick_alternate_endpoint(target_guid)
    if not alt_guid:
        print("no alternate ACTIVE endpoint available - cannot wake")
        return 2
    set_default_endpoint(alt_guid, PLAYBACK_ROLES)
    time.sleep(delay)
    set_default_endpoint(target_guid, PLAYBACK_ROLES)
    print(f"woke via {alt_guid} -> {target_guid}")
    return 0


def main(argv):
    args = argv[1:]

    def has(flag):
        # Match both "--flag" and "--flag=value" forms.
        return any(a == flag or a.startswith(flag + "=") for a in args)

    if has("--list"):
        for guid, name, desc, state in list_endpoints():
            print(f"{guid}  {STATE_NAMES.get(state, state):11} {name}  [{desc}]")
        return 0

    if has("--get"):
        role = E_MULTIMEDIA
        for a in args:
            if a.startswith("--role="):
                role = int(a.split("=", 1)[1])
        print(endpoint_guid(get_default_endpoint(role)) or "")
        return 0

    if has("--get-all"):
        # One "role guid" pair per line, so the caller can tell whether the user
        # is on R1 for the roles that actually carry playback audio.
        for role in (E_CONSOLE, E_MULTIMEDIA, E_COMMUNICATIONS):
            guid = endpoint_guid(get_default_endpoint(role)) or ""
            print(f"{role} {guid}")
        return 0

    if has("--find"):
        keyword = ""
        for a in args:
            if a.startswith("--find="):
                keyword = a.split("=", 1)[1]
        found = find_active_endpoint(keyword) if keyword else None
        print(found or "")
        return 0 if found else 1

    explicit = None
    for a in args:
        if not a.startswith("--"):
            explicit = a
            break
    target = resolve_target(explicit)

    if has("--alt"):
        print(pick_alternate_endpoint(target) or "")
        return 0 if target else 1

    if has("--wake"):
        alt = None
        for a in args:
            if a.startswith("--via="):
                alt = a.split("=", 1)[1]
        if not target:
            print(f"cannot resolve the '{DEFAULT_ENDPOINT_NAME}' endpoint; "
                  f"pass a GUID or set R1_ENDPOINT_GUID")
            return 2
        return wake(target, alt)

    if not target:
        print(f"cannot resolve the '{DEFAULT_ENDPOINT_NAME}' endpoint; "
              f"pass a GUID or set R1_ENDPOINT_GUID")
        return 2

    roles = (E_CONSOLE, E_MULTIMEDIA, E_COMMUNICATIONS)
    for a in args:
        if a.startswith("--roles="):
            roles = tuple(
                int(x) for x in a.split("=", 1)[1].split(",") if x.strip()
            )

    results = set_default_endpoint(target, roles)
    ok = True
    for role, hr in results:
        status = "OK" if hr == 0 else f"FAILED 0x{hr & 0xFFFFFFFF:08X}"
        print(f"role={role} ({ROLES[role]}): {status}")
        if hr != 0:
            ok = False
    print(f"target endpoint: {{0.0.0.00000000}}.{{{target}}}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
