"""Stage and publish the same reviewed AI Station commit on GitHub."""

import argparse
from pathlib import Path
import hashlib
import json
import re
import subprocess
import sys
from tempfile import TemporaryDirectory


REPOSITORY = "Ramtin-Karbaschi/ai-station"
REMOTE = f"https://github.com/{REPOSITORY}.git"
BRANCHES = ("main", "stage", "development")
ARTIFACTS = {
    "AIStation-Windows": ("AIStation-Setup.exe", "AIStation-Setup.exe.sha256", "AIStation-Setup.cdx.json"),
    "AIStation-Linux": ("AIStation-Linux.tar.gz", "AIStation-Linux.tar.gz.sha256"),
}


def git(*args):
    return subprocess.check_output(("git", *args), text=True, encoding="utf-8").strip()


def github(*args):
    return subprocess.check_output(("gh", *args), text=True, encoding="utf-8").strip()


def branch_heads(remote):
    refs = {f"refs/heads/{branch}": branch for branch in BRANCHES}
    lines = git("ls-remote", "--heads", remote, *refs).splitlines()
    heads = {refs[ref]: commit for commit, ref in (line.split() for line in lines)}
    if heads.keys() != set(BRANCHES):
        raise ValueError("The remote must have main, stage, and development.")
    return heads


def advance(remote, expected, candidate, branch, tag=None):
    git("merge-base", "--is-ancestor", expected[branch], candidate)
    if branch_heads(remote) != expected:
        raise ValueError("A branch moved during release preparation. Review the new tips before retrying.")
    specs = [f"{candidate}:refs/heads/{branch}"]
    if tag:
        tag_ref = f"refs/tags/{tag}"
        lines = git("ls-remote", "--tags", remote, tag_ref, f"{tag_ref}^{{}}").splitlines()
        tags = {ref: commit for commit, ref in (line.split() for line in lines)}
        tagged = tags.get(f"{tag_ref}^{{}}", tags.get(tag_ref))
        if tagged and tagged != candidate:
            raise ValueError(f"{tag} already points to a different commit.")
        if not tagged:
            specs.append(f"{candidate}:{tag_ref}")
    git("push", "--atomic", remote, *specs)
    expected_after = {**expected, branch: candidate}
    if branch_heads(remote) != expected_after:
        raise ValueError("A branch moved during promotion. Verify the remote before publishing.")


def validate_run(run_id, candidate):
    run = json.loads(github("api", f"repos/{REPOSITORY}/actions/runs/{run_id}"))
    if (
        run["head_sha"] != candidate
        or run["head_branch"] != "stage"
        or run["path"] != ".github/workflows/windows-release.yml"
        or run["event"] != "workflow_dispatch"
        or run["conclusion"] != "success"
    ):
        raise ValueError("Use a successful Workstation installer release run for the current Stage commit.")


def sha256(path):
    with path.open("rb") as data:
        return hashlib.file_digest(data, "sha256").hexdigest()


def download_assets(run_id, directory):
    for artifact in ARTIFACTS:
        github("run", "download", str(run_id), "--repo", REPOSITORY, "--name", artifact, "--dir", str(directory))
    files = [directory / name for names in ARTIFACTS.values() for name in names]
    digests = {path.name: f"sha256:{sha256(path)}" for path in files}
    for path in files:
        if path.suffix == ".sha256":
            expected = re.match(r"([a-fA-F0-9]{64})\s", path.read_text(encoding="utf-8-sig"))
            if not expected or digests[path.stem] != f"sha256:{expected[1].lower()}":
                raise ValueError(f"The supplied checksum does not match {path.stem}.")
    return files, digests


def find_release(tag):
    pages = json.loads(github("api", "--paginate", "--slurp", f"repos/{REPOSITORY}/releases?per_page=100"))
    return next((release for page in pages for release in page if release["tag_name"] == tag), None)


def verify_release_assets(release, digests):
    uploaded = {asset["name"]: asset["digest"] for asset in release["assets"] if asset["state"] == "uploaded"}
    if uploaded != digests:
        raise ValueError("The uploaded release assets do not match the accepted Stage artifacts.")


def publish(remote, heads, run_id, notes_file):
    candidate = heads["development"]
    if heads["stage"] != candidate:
        raise ValueError("Stage and development differ. Stage the intended commit and validate it before publishing.")
    validate_run(run_id, candidate)
    version = git("show", f"{candidate}:VERSION")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?", version):
        raise ValueError("The Stage commit does not contain a numeric release version.")
    tag = f"v{version}"
    notes_file = notes_file.resolve(strict=True)
    if not notes_file.is_file() or not notes_file.stat().st_size:
        raise ValueError("Supply a file with the reviewed public release notes.")
    with TemporaryDirectory(prefix="ai-station-release-") as temporary:
        files, digests = download_assets(run_id, Path(temporary))
        release = find_release(tag)
        if release:
            verify_release_assets(release, digests)
        advance(remote, heads, candidate, "main", tag)
        if not release:
            github(
                "release", "create", tag, "--repo", REPOSITORY, "--verify-tag", "--draft",
                "--title", f"AI Station {version}", "--notes-file", str(notes_file),
                *(str(path) for path in files),
            )
            release = find_release(tag)
            if not release:
                raise ValueError("The new release draft could not be read back.")
            verify_release_assets(release, digests)
        aligned = dict.fromkeys(BRANCHES, candidate)
        if branch_heads(remote) != aligned:
            raise ValueError("A branch moved before publication. Review the draft and rerun the release checks.")
        if release["draft"]:
            github("release", "edit", tag, "--repo", REPOSITORY, "--draft=false", "--latest")
        latest = json.loads(github("api", f"repos/{REPOSITORY}/releases/latest"))
        if latest["tag_name"] != tag or latest["draft"] or latest["prerelease"]:
            raise ValueError(f"{tag} is not the current public release.")
        verify_release_assets(latest, digests)
        if branch_heads(remote) != aligned:
            raise ValueError("A branch advanced after publication. Review the live branch tips.")
        print(f"{latest['html_url']}\nAll three branches match the released commit {candidate}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    actions.add_parser("status", help="Show the three current remote branch tips.")
    actions.add_parser("stage", help="Fast-forward Stage to the current development commit.")
    release = actions.add_parser("publish", help="Publish artifacts from the accepted Stage workflow run.")
    release.add_argument("--run-id", type=int, required=True)
    release.add_argument("--notes-file", type=Path, required=True)
    args = parser.parse_args()
    heads = branch_heads(REMOTE)
    if args.action == "status":
        print(json.dumps(heads, indent=2))
        return
    git("fetch", "--no-tags", REMOTE, *(f"refs/heads/{branch}" for branch in BRANCHES))
    if args.action == "stage":
        candidate = heads["development"]
        git("merge-base", "--is-ancestor", heads["main"], candidate)
        advance(REMOTE, heads, candidate, "stage")
        print(f"Stage is ready for acceptance at {candidate}.")
    else:
        publish(REMOTE, heads, args.run_id, args.notes_file)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
