"""Check every bundled per-100 g reference against the original local USDA files."""

import argparse
import csv
import hashlib
import io
import json
from pathlib import Path
import zipfile

SERVICE = Path(__file__).resolve().parents[1]
SURVEY_SHA256 = "5ccc25ec2777a8982fbb61378a42f415316173eb11e48c9a8ba4cb19f5a4f29c"
# This survey export uses USDA nutrient numbers in food_nutrient.nutrient_id.
NUTRIENTS = {208: "KCAL", 203: "G", 205: "G", 204: "G", 291: "G", 307: "MG"}


def read_rows(archive, table):
    (path,) = [n for n in archive.namelist() if n.endswith("/" + table + ".csv")]
    with archive.open(path) as raw, io.TextIOWrapper(raw, encoding="utf-8-sig") as src:
        yield from csv.DictReader(src)


def survey_records(archive, wanted):
    units = {r["nutrient_nbr"]: r["unit_name"] for r in read_rows(archive, "nutrient")}
    if any(units.get(str(code)) != unit for code, unit in NUTRIENTS.items()):
        raise ValueError("Wrong nutrient units in survey archive")
    names = {int(r["fdc_id"]): r["description"] for r in read_rows(archive, "food")}
    values = {}
    for row in read_rows(archive, "food_nutrient"):
        food, nutrient = int(row["fdc_id"]), int(row["nutrient_id"])
        if food in wanted and nutrient in NUTRIENTS:
            if (food, nutrient) in values:
                raise ValueError(f"Duplicate nutrient {nutrient} on {food}")
            values[food, nutrient] = float(row["amount"])
    for food in sorted(wanted):
        yield [food, names[food], *(values[food, n] for n in NUTRIENTS)]


def verify(path):
    if hashlib.sha256(path.read_bytes()).hexdigest() != SURVEY_SHA256:
        raise ValueError("Expected the original 2024-10-31 FoodData Central survey CSV archive")
    served = json.loads((SERVICE / "as-served.json").read_text(encoding="utf-8"))
    records = {row[0]: row for row in served["records"]}
    used = {i for _, ids in served["queries"] for i in ids}
    if len(records) != len(served["records"]) or used != records.keys():
        raise ValueError("Duplicate, unused or missing reference")
    sr = json.loads((SERVICE / "sr.json").read_text(encoding="utf-8"))
    sources = {row[0]: row for row in sr if row[0] in used}
    survey = used - sources.keys()
    with zipfile.ZipFile(path) as archive:
        sources.update((row[0], row) for row in survey_records(archive, survey))
    for food, row in records.items():
        if row != sources[food]:
            raise ValueError(f"Reference {food} does not match its USDA source")
    print(f"Verified {len(survey)} survey and {len(used) - len(survey)} SR Legacy records")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    verify(parser.parse_args().archive)
