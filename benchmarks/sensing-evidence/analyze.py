"""Summarize local capture metadata and recorded Windows/iPhone clocks. No pixel output."""
import argparse
import json
import math
import warnings
from collections import Counter, defaultdict
from datetime import datetime, timedelta
from pathlib import Path

from PIL import Image


def quantile(values, probability):
    ordered = sorted(values)
    if not ordered:
        return None
    position = (len(ordered) - 1) * probability
    lo = math.floor(position)
    return round(ordered[lo] + (position - lo) * (ordered[math.ceil(position)] - ordered[lo]), 3)


def stats(values):
    values = [v for v in values if v is not None]
    return dict(n=len(values), minimum=quantile(values, 0), p50=quantile(values, .5), p95=quantile(values, .95),
                maximum=quantile(values, 1))


def adjacent(values):
    return [b - a for a, b in zip(values, values[1:])]


def number(value):
    try:
        result = float(value)
        return result if math.isfinite(result) else None
    except (TypeError, ValueError, ArithmeticError):
        return None


def exif_metadata(file):
    # The DNG is a TIFF container. Read IFD metadata without decoding its sensor mosaic.
    with file.open("rb") as stream:
        if file.suffix.lower() == ".dng":
            metadata = Image.Exif()
            metadata.load_from_fp(stream)
        else:
            with Image.open(stream) as image:
                metadata = image.getexif()
                metadata.get_ifd(34665)  # Resolve the nested IFD before closing the MPO/JPEG.
        tags = {**metadata, **metadata.get_ifd(34665)}
    stamp = tags.get(36867)
    try:
        when = datetime.strptime(stamp, "%Y:%m:%d %H:%M:%S")
    except (TypeError, ValueError):
        when = None
    fraction = str(tags.get(37521, "")).strip()
    if when and fraction.isdigit():
        when = when.replace(microsecond=int(fraction[:6].ljust(6, "0")))
    return dict(model=str(tags.get(272, "")).strip(), when=when, subsecond=fraction.isdigit(),
                offset=bool(tags.get(36881)), iso=number(tags.get(34855)),
                shutter_ms=number(tags.get(33434)), ev_compensation=number(tags.get(37380)),
                aperture=number(tags.get(33437)))


def capture_archive(directory):
    totals, excluded, models, warnings_by_format = Counter(), Counter(), Counter(), Counter()
    stems = defaultdict(dict)
    for file in sorted(directory.iterdir()):
        suffix = file.suffix.lower()
        if not file.is_file() or suffix not in {".dng", ".jpeg", ".jpg"}:
            continue
        kind = "dng" if suffix == ".dng" else "jpeg"
        totals[kind] += 1
        try:
            with warnings.catch_warnings(record=True) as notices:
                warnings.simplefilter("always", UserWarning)
                meta = exif_metadata(file)
            if notices:
                warnings_by_format[kind] += 1
        except (OSError, ValueError, SyntaxError, KeyError, TypeError):
            excluded["metadata_unreadable"] += 1
            continue
        if meta["model"].casefold() != "luna ultra":
            excluded["other_or_missing_model"] += 1
            continue
        models[kind] += 1
        if meta["when"] is None:
            excluded["date_time_original_missing_or_invalid"] += 1
            continue
        # Pair inside this flat native archive only. Stems never leave memory.
        stems[file.stem.casefold()].setdefault(kind, []).append(meta)
    daily, pairs = defaultdict(list), Counter()
    for group in stems.values():
        if any(len(items) != 1 for items in group.values()):
            excluded["ambiguous_capture_stems"] += 1
            continue
        raw = next(iter(group.get("dng", [])), None)
        jpeg = next(iter(group.get("jpeg", [])), None)
        if raw and jpeg and raw["when"].replace(microsecond=0) != jpeg["when"].replace(microsecond=0):
            excluded["companion_time_mismatch_stems"] += 1
            continue
        pair = "matched_raw_jpeg" if raw and jpeg else "raw_only" if raw else "jpeg_only"
        chosen = dict(raw or jpeg)
        t, aperture, iso = chosen["shutter_ms"], chosen["aperture"], chosen["iso"]
        # ISO-normalized camera settings in stops. This is not a luminance meter.
        chosen["setting_ev100"] = (math.log2(aperture**2 / t) - math.log2(iso / 100)
                                  if all(v is not None and v > 0 for v in [t, aperture, iso]) else None)
        if chosen["shutter_ms"] is not None:
            chosen["shutter_ms"] *= 1000
        chosen["kind"] = pair
        daily[chosen["when"].date()].append(chosen)
        pairs[pair] += 1
    if not daily:
        raise ValueError("No native Luna captures with a valid DateTimeOriginal")
    first, last = min(daily), max(daily)
    span = (last - first).days + 1
    days = []
    for date in sorted(daily):
        rows = sorted(daily[date], key=lambda row: row["when"])
        intervals = [(b["when"] - a["when"]).total_seconds() for a, b in zip(rows, rows[1:])]
        days.append(dict(date=date.isoformat(), captures=len(rows), formats=dict(Counter(r["kind"] for r in rows)),
                         shutter_ms=stats(r["shutter_ms"] for r in rows), iso=stats(r["iso"] for r in rows),
                         exposure_bias_ev=stats(r["ev_compensation"] for r in rows),
                         aperture_f=stats(r["aperture"] for r in rows), setting_ev100=stats(r["setting_ev100"] for r in rows),
                         within_day_gap_s=stats(intervals),
                         same_timestamp_intervals=intervals.count(0)))
    starts = [first + timedelta(days=n) for n in range(max(1, span - 6))]
    def window(start):
        dates = [start + timedelta(days=i) for i in range(7)]
        return dict(start=start.isoformat(), days_with_captures=sum(d in daily for d in dates),
                    captures=sum(len(daily.get(d, [])) for d in dates))
    windows = [window(d) for d in starts]
    busiest = max(windows, key=lambda item: (item["days_with_captures"], item["captures"]))
    aligned_weeks = []
    for offset in range(0, span - 6, 7):
        start = first + timedelta(days=offset)
        summary = window(start)
        summary["with_raw"] = sum(r["kind"] != "jpeg_only" for i in range(7)
                                  for r in daily.get(start + timedelta(days=i), []))
        aligned_weeks.append(summary)
    all_rows = [r for rows in daily.values() for r in rows]
    return dict(files_by_format=dict(totals), model_verified_files=dict(models), exclusions=dict(excluded),
                files_with_metadata_parser_warning=dict(warnings_by_format),
                capture_formats=dict(pairs), unique_retained_captures=len(all_rows), calendar_span_days=span,
                active_dates=len(daily), dates_without_retained_capture=span - len(daily),
                retained_with_subseconds=sum(r["subsecond"] for r in all_rows),
                retained_with_utc_offset=sum(r["offset"] for r in all_rows),
                seven_day_windows=len(windows), most_active_seven_day_window=busiest,
                complete_nonoverlapping_weeks=aligned_weeks,
                largest_one_day_share=round(max(len(v) for v in daily.values()) / len(all_rows), 4),
                daily=days)


def recorded_sequence(file):
    run = json.loads(file.read_bytes())
    frames = run["frames"]
    host = [int(f["time"]) for f in frames]
    camera = [int(f["cameraTime"]) for f in frames]
    host_gaps, camera_gaps = adjacent(host), adjacent(camera)
    if (not host_gaps or any(v < 0 for v in host_gaps) or host[-1] <= host[0]
            or any(v < 0 for v in camera_gaps)):
        raise ValueError("Empty, non-increasing-span or reversing video clock; inspect the trace")
    elapsed_s = (host[-1] - host[0]) / 1000
    # Frame 0 ends at window start. Count only bytes of subsequent complete units.
    mbit_s = 8 * sum(f["bytes"] for f in frames[1:]) / elapsed_s / 1e6
    tracking = run.get("tracking", [])
    track_times = [int(f["time"]) for f in tracking]
    if any(v < 0 for v in adjacent(track_times)):
        raise ValueError("Tracking callback time reverses")
    zoom = [p for p in run.get("phases", []) if p.get("event") == "zoom"]
    def phase_delays(field):
        return [p[field] - p["at"] for p in zoom if isinstance(p.get(field), int) and p[field] >= p["at"]]
    return dict(sequence=file.parent.name.replace("zoom-live-", ""), frames=len(frames),
                first_to_last_s=round(elapsed_s, 3), host_cadence_hz=round((len(frames)-1)/elapsed_s, 3),
                payload_mbit_s=round(mbit_s, 3), host_gap_ms=stats(host_gaps), camera_stamp_gap_ms=stats(camera_gaps),
                abs_gap_difference_ms=stats(abs(a-b) for a, b in zip(host_gaps, camera_gaps)),
                host_gaps_gt_100ms=sum(gap > 100 for gap in host_gaps),
                camera_gaps_gt_100ms=sum(gap > 100 for gap in camera_gaps),
                host_only_gaps_gt_100ms=sum(a > 100 >= b for a, b in zip(host_gaps, camera_gaps)),
                camera_only_gaps_gt_100ms=sum(b > 100 >= a for a, b in zip(host_gaps, camera_gaps)),
                deliberate_preview_restarts=sum(p.get("event") == "preview-restart" for p in run["phases"]),
                native_tracking_callbacks=len(tracking), tracking_gap_ms=stats(adjacent(track_times)),
                zoom_phases=len(zoom), zoom_ack_delay_ms=stats(phase_delays("ackAt")),
                zoom_readback_delay_ms=stats(phase_delays("readAt")))


def iphone_trace(trace):
    events = trace["events"]
    kinds = Counter(e["kind"] for e in events)
    display = sorted(e["elapsedMs"] for e in events if e["kind"] == "viewfinder_frame" and e.get("stage") == "display_probe")
    return dict(build=trace["build"], recorded_events=len(events), omitted=trace.get("omitted"), events_by_type=dict(kinds),
                duration_ms=round(events[-1]["elapsedMs"] - events[0]["elapsedMs"], 3),
                display_probes=len(display), display_probe_gap_ms=stats(adjacent(display)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--photos", required=True, type=Path, help="Native flat Luna archive; immediate children only")
    parser.add_argument("--windows-runs", required=True, type=Path, help="Parent containing zoom-live-* run directories")
    parser.add_argument("--phone-traces", required=True, type=Path, help="Private v1 validation trace directory")
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    runs = [recorded_sequence(file) for file in sorted(args.windows_runs.glob("zoom-live-*/trace.json"))]
    phones = []
    for file in sorted(args.phone_traces.glob("*.json")):
        record = json.loads(file.read_bytes())
        if record.get("version") == 1 and record.get("events") and record["events"][0].get("kind") == "recording_started":
            phones.append(iphone_trace(record))
    if len(runs) < 2 or not phones:
        raise ValueError("Need at least two recorded Windows sequences and one phone trace")
    output = dict(schema_version=1, archive=capture_archive(args.photos), windows=runs, iphone=phones)
    args.output.write_text(json.dumps(output, indent=2, ensure_ascii=True) + "\n", encoding="utf-8")
    print(f"{output['archive']['unique_retained_captures']} captures, {len(runs)} sequences, {len(phones)} phone traces")


if __name__ == "__main__":
    main()

