"""Check the changelog headings, dates, and reference links."""

import re
from datetime import date
from pathlib import Path


CHANGELOG = Path("CHANGELOG.md")
RELEASE_HEADING = re.compile(
    r"## \[((?:minimal\.)?[0-9]{8})\] - ([0-9]{4}-[0-9]{2}-[0-9]{2})"
    r"(?: \[YANKED\])?"
)
CATEGORIES = {"Added", "Changed", "Deprecated", "Removed", "Fixed", "Security"}
LINK_DEFINITION = re.compile(r"\[([^\]]+)\]:\s+https://\S+")


def check_changelog(lines: list[str]) -> None:
    if not lines or lines[0] != "# Changelog":
        raise ValueError("line 1 must be '# Changelog'")

    headings = [
        (number, line) for number, line in enumerate(lines, 1) if line.startswith("## ")
    ]
    if not headings or headings[0][1] != "## [Unreleased]":
        raise ValueError("the first level-two heading must be '## [Unreleased]'")

    versions = {"unreleased"}
    previous_date = date.max
    for number, heading in headings[1:]:
        match = RELEASE_HEADING.fullmatch(heading)
        if match is None:
            raise ValueError(f"line {number}: expected '## [image-tag] - YYYY-MM-DD'")
        version, date_text = match.groups()
        if version in versions:
            raise ValueError(f"line {number}: duplicate release {version}")
        try:
            release_date = date.fromisoformat(date_text)
        except ValueError as error:
            raise ValueError(f"line {number}: invalid release date {date_text}") from error
        if release_date > previous_date:
            raise ValueError(f"line {number}: list releases newest first")
        versions.add(version)
        previous_date = release_date

    categories = set()
    for number, line in enumerate(lines, 1):
        if line.startswith("## "):
            categories.clear()
        elif line.startswith("### "):
            category = line.removeprefix("### ")
            if number < headings[0][0] or category not in CATEGORIES:
                raise ValueError(f"line {number}: unexpected category {category!r}")
            if category in categories:
                raise ValueError(f"line {number}: duplicate category {category}")
            categories.add(category)

    links = {
        match[1].casefold() for line in lines if (match := LINK_DEFINITION.fullmatch(line))
    }
    if missing := versions - links:
        raise ValueError(f"missing HTTPS reference links for {', '.join(sorted(missing))}")


if __name__ == "__main__":
    try:
        check_changelog(CHANGELOG.read_text(encoding="utf-8").splitlines())
    except (OSError, ValueError) as error:
        raise SystemExit(f"{CHANGELOG}: {error}") from error
