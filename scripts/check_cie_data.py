#!/usr/bin/env python3
"""Validate pinned official CIE files and independently integrate D65 (Python stdlib only).

--fetch downloads into a temporary directory, validates everything, then replaces the six files.
No flag validates the checked-in copies without network access.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import math
import shutil
import tempfile
from decimal import Decimal
from pathlib import Path
from typing import Any, NamedTuple
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1] / "Sources/D65Core/Resources/CIE"

Table = list[list[Decimal]]  # one row per wavelength: the wavelength in nm, then the values at it
Metadata = dict[str, Any]  # the JSON the CIE publishes beside a table


class Source(NamedTuple):
    """An official CIE table and what is pinned about it: its files, its 1 nm grid and its checksums."""

    name: str  # the CSV, under the same name here and on the CIE server
    metadata_suffix: str  # added to the name, it gives the metadata JSON published beside the CSV
    first: int  # first wavelength, nm
    last: int  # last wavelength, nm
    columns: int  # values per row, the wavelength included
    md5: str
    sha256: str


SOURCES = [
    Source(
        name="CIE_xyz_1931_2deg.csv",
        metadata_suffix="_metadata.json",
        first=360,
        last=830,
        columns=4,
        md5="17cca777db64b17170f06f67ce9d3ab7",
        sha256="fa663e3535a7e0763a745993a1f0a192eb0275ac46ad2d1befd7626841e713c1",
    ),
    Source(
        name="CIE_cfb_stv_2deg.csv",
        metadata_suffix="_metadata.json",
        first=390,
        last=830,
        columns=4,
        md5="472cc50b14a6cf41ba9f08f8935aedc8",
        sha256="a10751ec8aecdb023f16ba079557e7fb794806884fe3da982dd63da285f872a9",
    ),
    Source(
        name="CIE_cfb_stv_10deg.csv",
        metadata_suffix="_metadata.json",
        first=390,
        last=830,
        columns=4,
        md5="c8504e70d7f4760253a0a4d3a42b7d20",
        sha256="9019a35f8f51215e245f818e87d4251147d1925a8fbe9a49944fe7f011f16e38",
    ),
    Source(
        name="CIE_std_illum_D65.csv",
        metadata_suffix="_metadata_v2.json",
        first=300,
        last=830,
        columns=2,
        md5="03d4eb9b837c60671627c946fb534deb",
        sha256="e76f210bffff3d552ef7113025da5f325d5dfec200dd4b878b1a2f3a507032cb",
    ),
]


def check_checksums(source: Source, payload: bytes, meta: Metadata) -> None:
    """Require the pinned checksums to match both the CSV bytes and the checksums the metadata declares."""
    official = {item["hashMethod"]: item["checksum"] for item in meta["checksums"]}
    for method, expected in [("md5", source.md5), ("sha256", source.sha256)]:
        if official[method] != expected or hashlib.new(method, payload).hexdigest() != expected:
            message = f"{source.name}: {method} differs from pinned CIE checksum"
            raise ValueError(message)


def read_table(source: Source, payload: bytes) -> Table:
    """Parse the CSV as exact decimals and require one well-formed row for every wavelength of the grid."""
    rows = [[Decimal(v) for v in row] for row in csv.reader(io.StringIO(payload.decode("utf-8")))]
    if len(rows) != source.last - source.first + 1:
        message = f"{source.name}: missing/extra wavelengths"
        raise ValueError(message)
    for wavelength, row in zip(range(source.first, source.last + 1), rows):
        if len(row) != source.columns or not all(v.is_finite() and v >= 0 for v in row) or row[0] != wavelength:
            message = f"{source.name}: invalid row at {wavelength} nm"
            raise ValueError(message)
    return rows


def check_published_validations(source: Source, rows: Table, meta: Metadata) -> None:
    """Recompute the two self-checks the metadata publishes, the column sums and a sample row, and compare."""
    validations = meta["datatableInfo"]["validations"]
    if {v["validationType"] for v in validations} != {"sumOfColumns", "sampleRow"}:
        message = f"{source.name}: unexpected validation definitions"
        raise ValueError(message)
    for validation in validations:
        if validation["validationType"] == "sumOfColumns":
            expected = json.loads(validation["validationValue"], parse_float=Decimal, parse_int=Decimal)
            actual = [sum(row[i] for row in rows) for i in range(source.columns)]
        else:
            expected = [Decimal(v) for v in validation["validationValue"].split(",")]
            actual = rows[int(validation["validationParameter"]) - 1]  # CIE sample rows are 1-based.
        if actual != expected:
            message = f"{source.name}: failed published {validation['validationType']}: {actual} vs {expected}"
            raise ValueError(message)


def check_grids(source: Source, meta: Metadata) -> None:
    """Require the wavelength grid the metadata declares for each column to be the pinned one.

    One known difference is reported and accepted: the D65 metadata starts its spectrum column
    at 360 nm, while the CSV that its checksums cover starts at 300 nm.
    """
    for column, header in enumerate(meta["datatableInfo"]["columnHeaders"]):
        grid = (header["wavelength_first"], header["wavelength_last"], header["wavelength_step"])
        if grid != (source.first, source.last, 1):
            if source.name == "CIE_std_illum_D65.csv" and column == 1 and grid == (360, 830, 1):
                print("NOTE: D65 metadata spectrum column starts at 360 nm; checksum-valid CSV starts at 300 nm.")
            else:
                message = f"{source.name}: unexpected metadata grid {grid}"
                raise ValueError(message)


def validate_source(directory: Path, source: Source) -> Table:
    """Check one table's CSV and metadata in `directory` against everything pinned, and return its rows."""
    payload = (directory / source.name).read_bytes()
    meta: Metadata = json.loads((directory / (source.name + source.metadata_suffix)).read_bytes())
    check_checksums(source, payload, meta)
    rows = read_table(source, payload)
    check_published_validations(source, rows, meta)
    check_grids(source, meta)
    if meta["rightsList"][0]["rightsIdentifier"] != "CC BY-SA 4.0":
        message = f"{source.name}: review changed licensing metadata"
        raise ValueError(message)
    print(
        f"PASS {source.name}: {len(rows)} rows, {source.first}–{source.last} nm / 1 nm; "
        "MD5, SHA-256, grids, values, column sums, sample row"
    )
    return rows


def report_d65_white(tables: dict[str, Table]) -> None:
    """Integrate the D65 spectrum against each observer's colour-matching functions and print the white."""
    spectrum = {int(row[0]): row[1] for row in tables["CIE_std_illum_D65.csv"]}
    for name in ("CIE_xyz_1931_2deg.csv", "CIE_cfb_stv_2deg.csv", "CIE_cfb_stv_10deg.csv"):
        # Decimal summation provides an independent check of the Swift Double implementation.
        xyz = [sum(spectrum[int(row[0])] * row[channel] for row in tables[name]) for channel in (1, 2, 3)]
        white = [v / xyz[1] for v in xyz]
        xy = [v / sum(xyz) for v in xyz[:2]]
        if not all(math.isfinite(float(v)) for v in white + xy):
            message = f"{name}: non-finite D65 integral"
            raise ValueError(message)
        print(f"{name} D65 XYZ (Y=1): " + ", ".join(f"{v:.16f}" for v in white))
        print("  xy: " + ", ".join(f"{v:.16f}" for v in xy))


def validate(directory: Path) -> None:
    """Validate every pinned CIE file in `directory`, then report D65 under each observer."""
    tables = {source.name: validate_source(directory, source) for source in SOURCES}
    report_d65_white(tables)


def main() -> None:
    """Validate the checked-in files, or with --fetch a fresh download, which then replaces them."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--fetch", action="store_true", help="fetch official files and replace local copies only after validation"
    )
    args = parser.parse_args()
    if not args.fetch:
        validate(ROOT)
        return
    with tempfile.TemporaryDirectory(prefix="d65-cie-") as temporary:
        directory = Path(temporary)
        for source in SOURCES:
            for filename in (source.name, source.name + source.metadata_suffix):
                # The URL is spelled out in the call, so that the request is visibly bound to HTTPS.
                with urlopen(f"https://files.cie.co.at/Publications-datasets/{filename}", timeout=60) as response:
                    (directory / filename).write_bytes(response.read())
        validate(directory)
        ROOT.mkdir(parents=True, exist_ok=True)
        for file in directory.iterdir():
            shutil.copyfile(file, ROOT / file.name)


if __name__ == "__main__":
    main()
