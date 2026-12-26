"""Source guards and arithmetic models, not compiled driver tests."""
import hashlib
from pathlib import Path
import re

if not __debug__:
    raise RuntimeError("Run with assertions enabled")

root = Path(__file__).resolve().parents[1]
c = (root / "d30_hwmon.c").read_text()
conf = (root / "dkms.conf").read_text()
common = (root / "lifecycle.sh").read_text()
version = "1.5.1"
assert re.findall(r'MODULE_VERSION\("([^"]+)"\)', c) == [version]
assert re.findall(r'^VERSION=(.+)$', common, re.M) == [version]
assert re.findall(r'^PACKAGE_VERSION="([^"]+)"', conf, re.M) == [version]
assert 'PACKAGE_NAME="d30-hwmon"' in conf and 'BUILT_MODULE_NAME[0]="d30_hwmon"' in conf
assert re.findall(r'^AUTOINSTALL=(.*)$', conf, re.M) == ['"yes"']
assert 'NAME=d30-hwmon\nMODULE=d30_hwmon\n' in common
assert '#define DRVNAME "d30_hwmon"' in c
assert 'hwmon_device_register_with_groups(\n\t\tNULL, DRVNAME, NULL, d30_groups)' in c
assert (root / "Makefile").read_text().strip() == "obj-m += d30_hwmon.o"
print("PASS release metadata and registration")

# Audited 784350f core, excluding comments. Review any change to this boundary.
core = c[c.index("static u8 __d30_read"):c.index("static int __init")]
core = re.sub(r"/\*.*?\*/", "", core, flags=re.S)
assert hashlib.sha256(core.encode()).hexdigest() == "c33381495611e19b710589be3e033f7864af1c82e8b9ca95aee3b7672e4ae595"
attrs = re.findall(r"SENSOR_DEVICE_ATTR_RO\((\w+), (\w+), (\d+)\)", c)
registered = re.findall(r"&sensor_dev_attr_(\w+)\.dev_attr\.attr,", c)
assert [a[0] for a in attrs] == registered and len(set(registered)) == len(attrs) == 42
assert "SENSOR_DEVICE_ATTR_RW" not in c and "DEVICE_ATTR_WO" not in c
for name, show, index in attrs:
    prefix, start, count = {"temp": ("temp", 1, 7), "fan": ("fan", 1, 3),
                            "voltage": ("in", 0, 7), "intrusion": ("intrusion", 0, 1)}[show.split("_")[0]]
    suffix = "alarm" if show == "intrusion" else show.partition("_")[2] or "input"
    assert int(index) < count and name == f"{prefix}{int(index)+start}_{suffix}"


def array(name):
    values = re.search(name + r"\[\] = \{([^}]+)", core)[1]
    return [x.strip().strip('"') for x in values.split(",") if x.strip()]


assert array("temp_labels") == [f"System temperature{i}" for i in range(1, 5)] + [
    "CPU Package (EC mirror)", "System temperature7", "System temperature8"]
assert array("fan_labels") == ["Fan1 Speed", "Fan3 Speed", "Fan7 Speed"]
assert array("voltage_labels") == "VIN1 VIN2 VIN3 EC_VIN0 EC_VIN5 3VCC 3VSB".split()
assert array("temp_regs") == "0x00 0x02 0x04 0x06 0x08 0x0c 0x0e".split()
assert array("fan_regs") == "0x28 0x2c 0x34".split()
assert array("voltage_regs") == "0x19 0x1a 0x1b 0x1c 0x21 0x24 0x26".split()
print("PASS audited sensor core, 42 attributes, labels and maps")

for key, value in dict(PAGE="0xA00", INDEX="0xA01", DATA="0xA02", INTRUSION_PORT="0x466",
                       INTRUSION_MASK="BIT(0)", SIO_INDEX="0x2e", SIO_DATA="0x2f",
                       SIO_LDN_HWM="0x0b", SIO_DEVID_HI="0xb2", SIO_REG_LDSEL="0x07",
                       SIO_REG_DEVID="0x20", SIO_REG_ENABLE="0x30", SIO_REG_ADDR="0x60").items():
    assert re.search(r"#define D30_" + key + r"\s+(\S+)", c)[1] == value
writes = re.findall(r"\bout\w*\s*\(([^;]+)\);", c)
assert [w.split(",")[-1].strip() for w in writes] == [
    "D30_SIO_INDEX", "D30_SIO_DATA", "D30_SIO_INDEX", "D30_SIO_INDEX", "D30_SIO_INDEX",
    "D30_SIO_INDEX", "D30_SIO_INDEX", "D30_PAGE", "D30_PAGE", "D30_INDEX", "D30_PAGE", "D30_PAGE"]
reject = c[c.index("if ((device_id >> 8) != D30_SIO_DEVID_HI)"):c.index("d30_superio_outb(D30_SIO_REG_LDSEL")]
assert reject.index("outb(0xaa") < reject.index("release_region") < reject.index("return -ENODEV")
assert c.index("dmi_check_system(") < c.index("err = d30_detect_nct6681()")
print("PASS I/O destinations and family rejection order")

assert "(raw / 128) * 500" in c and "(hi << 8) | lo" in c and "raw * voltage_scale[idx]" in c
for word in range(65536):
    hi, lo = divmod(word, 256)
    assert (hi << 8) | lo == word
    signed = int.from_bytes(bytes([hi, lo]), "big", signed=True)
    # C truncates toward zero, including negative sub-steps.
    mc = int(signed / 128) * 500
    assert mc == (1 if signed >= 0 else -1) * (abs(signed) // 128) * 500
    if signed % 128 == 0:
        assert mc == signed * 1000 / 256
for channel, scale in enumerate(map(int, array("voltage_scale"))):
    for raw in range(256):
        assert raw * scale == raw * (8 if channel < 5 else 16)
print("PASS 65536 temperature and fan words, 1792 voltage cases")
