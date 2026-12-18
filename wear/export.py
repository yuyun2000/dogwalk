#!/usr/bin/env python3
"""Read completed debug recordings over an already authorized ADB connection."""
import argparse
import csv
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import zlib

BASE = Path(__file__).resolve().parent
LOCAL = BASE / ".local/adb/platform-tools/adb"
APP = "com.yunxuanwu.dogwalk.collar"
IMU = struct.Struct("<Bqfff")


def export(serial):
    def read(*command):
        return subprocess.check_output([os.environ.get("ADB", str(LOCAL) if LOCAL.exists() else "adb"),
                                        "-s", serial, "exec-out", "run-as", APP, *command])

    target = BASE / "build"
    target.mkdir(exist_ok=True)
    dest = Path(tempfile.mkdtemp(dir=target, prefix="export-"))
    sessions = read("ls", "files/walks").decode().split()
    count = 0
    for session in sessions:
        if not re.fullmatch("[a-f0-9]{8}", session):
            continue
        path = "files/walks/" + session
        if b"walk.dwck" not in read("ls", path).split():
            continue
        track = read("cat", path + "/walk.dwck")
        if track[:4] != b"DWCK" or len(track) < 42 or zlib.crc32(track[:-4]) != int.from_bytes(track[-4:], "little"):
            raise ValueError("DWCK integrity check failed")
        raw = read("cat", path + "/imu.bin")
        if len(raw) % IMU.size:
            raise ValueError("Incomplete IMU sample")
        (dest / (session + ".dwck")).write_bytes(track)
        (dest / (session + ".bin")).write_bytes(raw)
        with (dest / (session + ".csv")).open("w", encoding="utf-8", newline="") as f:
            output = csv.writer(f)
            output.writerow(["elapsed_ns", "sensor", "x", "y", "z"])
            for kind, ns, x, y, z in IMU.iter_unpack(raw):
                output.writerow([ns, {1: "accel_m_s2", 4: "gyro_rad_s"}[kind], x, y, z])
        count += 1
    print(f"Exported {count} walks to wear/build/{dest.name}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("serial", help="ADB serial from adb devices")
    export(parser.parse_args().serial)
