"""sensorkit_report.py must count every SensorKit upload, including files the
phone renamed with a -N suffix after an index collision."""
from sensorkit_report import KEY_RE


def test_matches_plain_and_suffixed_names():
    for key in ("uploads/P01/other/20261122T011625_ff4f545b_sensorkit_gyro_phone_00302.csv",
                "uploads/P01/other/20261122T011625_ff4f545b_sensorkit_gyro_phone_00293-1.csv",
                "uploads/P01/other/20261122T011625_ff4f545b_sensorkit_pressure_phone_90013.csv",
                "uploads/other/20260914T101010_sensorkit_accel_watch_00001.csv"):
        m = KEY_RE.match(key)
        assert m, key
        assert m.group(2).startswith("sensorkit_")


def test_suffixed_name_keeps_sensor_and_stamp():
    m = KEY_RE.match("uploads/P01/other/20261122T011625_ff4f545b_sensorkit_accel_phone_00239-1.csv")
    assert m.group(1) == "20261122T011625"
    assert m.group(2) == "sensorkit_accel_phone"


def test_rejects_non_sensorkit_and_part_files():
    assert not KEY_RE.match("uploads/P01/other/20261122T011625_ff4f545b_locations_2026-11-21.txt")
    assert not KEY_RE.match("uploads/P01/other/20261122T011625_ff4f545b_sensorkit_gyro_phone_00293.csv.part")
