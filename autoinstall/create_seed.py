import os
import pycdlib

base = r"C:\ESXi-Automation\autoinstall"

for vm in ["ubuntu-01", "ubuntu-02", "ubuntu-03"]:
    folder = os.path.join(base, vm)
    iso_path = os.path.join(folder, "seed.iso")

    if os.path.exists(iso_path):
        print(f"[SKIP] {vm}: seed ISO already exists")
        continue

    iso = pycdlib.PyCdlib()
    iso.new(interchange_level=3, vol_ident="CIDATA", joliet=3)

    iso.add_file(
        os.path.join(folder, "user-data"),
        iso_path="/USERDATA.;1",
        joliet_path="/user-data"
    )

    iso.add_file(
        os.path.join(folder, "meta-data"),
        iso_path="/METADATA.;1",
        joliet_path="/meta-data"
    )

    iso.write(iso_path)
    iso.close()

    print(f"{vm} seed ISO created!")