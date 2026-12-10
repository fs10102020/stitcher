#!/usr/bin/env python3
"""Low-memory content checks shared by release artifact validators."""

from __future__ import annotations

import os
import tarfile
import zipfile
from pathlib import Path, PurePosixPath
from typing import BinaryIO, Iterable

_FORBIDDEN_PARTS = frozenset(
    {
        ".git",
        ".gradle",
        "__pycache__",
        "build",
        "cache",
        "caches",
        "debug",
        "symbol",
        "symbols",
    }
)
_FORBIDDEN_SUBSTRINGS = (
    "ffmpeg",
    "ffprobe",
    "libavcodec",
    "libavformat",
    "libavutil",
    "libswscale",
    "id_rsa",
    "private-key",
    "private_key",
    "credentials",
    "secret",
)
_FORBIDDEN_SUFFIXES = (
    ".dSYM",
    ".dwo",
    ".key",
    ".keystore",
    ".jks",
    ".map",
    ".p12",
    ".pfx",
    ".pem",
    ".pdb",
)
_EXECUTABLE_SUFFIXES = (".bat", ".cmd", ".com", ".exe", ".ps1", ".sh")
_PRIVATE_MARKERS = (
    b"-----begin private key",
    b"-----begin rsa private key",
    b"-----begin ec private key",
    b"-----begin openssh private key",
)
_BINARY_MARKERS = (
    b"libavcodec.so",
    b"libavformat.so",
    b"libavutil.so",
    b"libswscale.so",
    b"libavcodec.dylib",
    b"libavformat.dylib",
    b"avcodec-",
    b"avformat-",
    b"avutil-",
    b"swscale-",
)
_MAX_SCAN_CHUNK = 64 * 1024


def normalize_entry_name(name: str) -> str:
    return str(PurePosixPath(name.replace("\\", "/")))


def path_violation(name: str) -> str | None:
    normalized = normalize_entry_name(name)
    lowered = normalized.lower()
    parts = tuple(part.lower() for part in PurePosixPath(normalized).parts)
    if any(part in _FORBIDDEN_PARTS for part in parts):
        return "debug symbols or build/cache material"
    if any(token in lowered for token in _FORBIDDEN_SUBSTRINGS):
        return "bundled FFmpeg or secret material"
    basename = PurePosixPath(normalized).name
    if any(basename.lower().endswith(suffix.lower()) for suffix in _FORBIDDEN_SUFFIXES):
        return "debug symbols or signing/key material"
    return None


def is_shared_library(name: str) -> bool:
    lowered = normalize_entry_name(name).lower()
    basename = PurePosixPath(lowered).name
    return basename.endswith((".dll", ".so")) or ".so." in basename


def _is_allowed_library(name: str, prefixes: Iterable[str]) -> bool:
    normalized = normalize_entry_name(name)
    if not is_shared_library(normalized):
        return False
    for prefix in prefixes:
        normalized_prefix = normalize_entry_name(prefix).rstrip("/")
        if not normalized_prefix or normalized.startswith(normalized_prefix + "/"):
            return True
    return False


def _read_stream_markers(stream: BinaryIO, initial: bytes = b"") -> str | None:
    carry = initial.lower()[-max(map(len, _PRIVATE_MARKERS + _BINARY_MARKERS)) :]
    markers = tuple((marker, "private key material") for marker in _PRIVATE_MARKERS) + tuple(
        (marker, "bundled FFmpeg") for marker in _BINARY_MARKERS
    )
    while True:
        chunk = stream.read(_MAX_SCAN_CHUNK)
        if not chunk:
            return None
        haystack = carry + chunk.lower()
        for marker, reason in markers:
            if marker in haystack:
                return reason
        carry = haystack[-max(map(len, _PRIVATE_MARKERS + _BINARY_MARKERS)) :]


def _entry_error(description: str, name: str, reason: str) -> str:
    return f"{description} contains {reason}: {name}"


def validate_zip_content(
    path: Path,
    errors: list[str],
    description: str,
    *,
    allowed_executables: Iterable[str],
    shared_library_prefixes: Iterable[str] = (),
) -> None:
    allowed = {normalize_entry_name(name) for name in allowed_executables}
    try:
        with zipfile.ZipFile(path) as archive:
            for info in archive.infolist():
                if info.filename.replace("\\", "/").endswith("/"):
                    continue
                name = normalize_entry_name(info.filename)
                reason = path_violation(name)
                if reason is not None:
                    errors.append(_entry_error(description, name, reason))
                    continue
                mode = (info.external_attr >> 16) & 0o777
                executable_name = name in allowed
                library_name = _is_allowed_library(name, shared_library_prefixes)
                suffix_executable = name.lower().endswith(_EXECUTABLE_SUFFIXES)
                if (mode & 0o111 or suffix_executable) and not (
                    executable_name or library_name
                ):
                    errors.append(_entry_error(description, name, "an undeclared executable"))
                with archive.open(info) as member:
                    head = member.read(4)
                    if head.startswith((b"MZ", b"\x7fELF")) and not (
                        executable_name or library_name
                    ):
                        errors.append(_entry_error(description, name, "an undeclared executable"))
                    marker = _read_stream_markers(member, head)
                    if marker is not None:
                        errors.append(_entry_error(description, name, marker))
    except (OSError, zipfile.BadZipFile, RuntimeError) as exc:
        errors.append(f"{description} content policy could not inspect the archive: {exc}")


def validate_tar_content(
    path: Path,
    errors: list[str],
    description: str,
    *,
    allowed_executables: Iterable[str],
    shared_library_prefixes: Iterable[str] = (),
) -> None:
    allowed = {normalize_entry_name(name) for name in allowed_executables}
    try:
        with tarfile.open(path, mode="r:xz") as archive:
            for member in archive.getmembers():
                if not member.isfile():
                    continue
                name = normalize_entry_name(member.name)
                reason = path_violation(name)
                if reason is not None:
                    errors.append(_entry_error(description, name, reason))
                    continue
                executable_name = name in allowed
                library_name = _is_allowed_library(name, shared_library_prefixes)
                if member.mode & 0o111 and not (executable_name or library_name):
                    errors.append(_entry_error(description, name, "an undeclared executable"))
                source = archive.extractfile(member)
                if source is None:
                    continue
                with source:
                    head = source.read(4)
                    if head.startswith((b"MZ", b"\x7fELF")) and not (
                        executable_name or library_name
                    ):
                        errors.append(_entry_error(description, name, "an undeclared executable"))
                    marker = _read_stream_markers(source, head)
                    if marker is not None:
                        errors.append(_entry_error(description, name, marker))
    except (OSError, tarfile.TarError) as exc:
        errors.append(f"{description} content policy could not inspect the archive: {exc}")


def _is_safe_relative_symlink(root: Path, path: Path) -> bool:
    try:
        raw_target = os.readlink(path)
    except OSError:
        return False
    target_path = Path(raw_target)
    if target_path.is_absolute():
        return False
    try:
        resolved_root = root.resolve()
        resolved_target = (path.parent / target_path).resolve()
        rel_target = resolved_target.relative_to(resolved_root).as_posix()
    except (OSError, ValueError):
        return False
    return path_violation(rel_target) is None


def validate_tree_content(
    root: Path,
    errors: list[str],
    description: str,
    *,
    allowed_executables: Iterable[str],
    shared_library_prefixes: Iterable[str] = (),
) -> None:
    allowed = {normalize_entry_name(name) for name in allowed_executables}
    try:
        paths = sorted(root.rglob("*"))
    except OSError as exc:
        errors.append(f"{description} content policy could not enumerate the tree: {exc}")
        return
    for path in paths:
        relative = normalize_entry_name(path.relative_to(root).as_posix())
        if path.is_symlink():
            reason = path_violation(relative)
            if reason is not None:
                errors.append(_entry_error(description, relative, reason))
            elif not _is_safe_relative_symlink(root, path):
                errors.append(_entry_error(description, relative, "an unsafe symlink"))
            continue
        if not path.is_file():
            continue
        reason = path_violation(relative)
        if reason is not None:
            errors.append(_entry_error(description, relative, reason))
            continue
        try:
            mode = path.stat().st_mode & 0o777
            with path.open("rb") as source:
                head = source.read(4)
                marker = _read_stream_markers(source, head)
        except OSError as exc:
            errors.append(f"{description} could not read {relative}: {exc}")
            continue
        executable_name = relative in allowed
        library_name = _is_allowed_library(relative, shared_library_prefixes)
        if (mode & 0o111 or head.startswith((b"MZ", b"\x7fELF"))) and not (
            executable_name or library_name
        ):
            errors.append(_entry_error(description, relative, "an undeclared executable"))
        if marker is not None:
            errors.append(_entry_error(description, relative, marker))


def validate_binary_file(path: Path, errors: list[str], description: str) -> None:
    try:
        with path.open("rb") as source:
            marker = _read_stream_markers(source)
    except OSError as exc:
        errors.append(f"{description} content policy could not inspect the file: {exc}")
        return
    if marker is not None:
        errors.append(f"{description} contains {marker}")


__all__ = [
    "path_violation",
    "validate_binary_file",
    "validate_tar_content",
    "validate_tree_content",
    "validate_zip_content",
]
