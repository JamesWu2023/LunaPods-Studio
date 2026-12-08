"""Compare Windows first-draft tone policies on real MIT–Adobe FiveK expert renderings.

Defaults to existing public thumbnail cache; pass --fetch to populate from MIT.
Changes in tone are evaluated between already edited photographic outputs.
"""
from __future__ import annotations

import argparse
import io
import json
import math
import re
import tempfile
import time
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from urllib.error import URLError
from urllib.parse import quote, unquote, urlsplit
from urllib.request import Request, urlopen

import numpy as np
from PIL import Image, ImageCms, ImageOps

HERE = Path(__file__).resolve().parent
BANK = HERE.parents[1] / "outputs/LunaPods-RAW-Sweet-Spot/starter-bank"
CACHE = Path(tempfile.gettempdir()) / "lunapods-fivek-expert-thumbnails-v1"
EXPERTS = "abde"
LEVELS = np.linspace(-0.8, 0.8, 17)
GRID = np.array([(b, c) for b in LEVELS for c in LEVELS])
QUANTILES = np.arange(0.05, 1.0, 0.05)
BASE = ("input_unchanged", "global_mean", "category_light", "online_ridge", "centered_ridge")
EXPLORATORY = ("half_strength_ridge", "mean_lstar_residual", "quantile_residual_ridge")
PROBES = BASE + EXPLORATORY + ("nested_selector",)
SEED = 120326


def records(bank):
    return json.loads((bank / "provenance.json").read_text(encoding="utf-8-sig"))


def record_url(row, expert):
    src = urlsplit(row["thumb"])
    segments = src.path.split("/")
    if (expert not in "abcde" or src.scheme != "https" or src.netloc != "data.csail.mit.edu" or
            segments[:-1] != ["", "graphics","fivek","img","thmb_c"] or
            not re.fullmatch(r"a[0-9]{4}", row["id"]) or
            not segments[-1].startswith(row["id"] + "-") or not segments[-1].endswith(".jpg")):
        raise ValueError("Unexpected MIT source in local provenance")
    return f"https://data.csail.mit.edu/graphics/fivek/img/thmb_{expert}/" + quote(unquote(segments[-1]), safe="-._")


def filename(cache, row, expert):
    record_url(row, expert)
    return cache / (row["id"] + "-" + expert + ".jpg")


def fetch(bank, cache, roster=None):
    roster = records(bank) if roster is None else roster
    cache.mkdir(parents=True, exist_ok=True)
    for license_url in sorted({r["license_url"] for r in roster}):
        approved = {"https://data.csail.mit.edu/graphics/fivek/legal/" + name
                    for name in ("LicenseAdobe.txt", "LicenseAdobeMIT.txt", "LicenseMIT.txt")}
        if license_url not in approved:
            raise ValueError("Unexpected research license URL")
        license_file = cache / PurePosixPath(urlsplit(license_url).path).name
        if not license_file.exists():
            with urlopen(license_url, timeout=30) as response:
                terms = response.read(20000)
            if b"RESEARCH LICENSE" not in terms.upper():
                raise ValueError("Unexpected license contents")
            license_file.write_bytes(terms)

    def one(pair):
        row, expert = pair
        path = filename(cache, row, expert)
        if path.exists():
            return 0
        for attempt in range(3):
            try:
                with urlopen(Request(record_url(row, expert), headers={"User-Agent":"LunaPods coursework thumbnail evaluation"}), timeout=30) as response:
                    if urlsplit(response.geturl()).netloc != "data.csail.mit.edu":
                        raise ValueError("Unexpected redirect")
                    data = response.read(2_000_001)
                if len(data) > 2_000_000:
                    raise ValueError("Unexpected thumbnail size")
                with Image.open(io.BytesIO(data)) as img:
                    if img.format != "JPEG" or min(img.size) < 32:
                        raise ValueError("Invalid thumbnail")
                    img.verify()
                with tempfile.NamedTemporaryFile(dir=cache, suffix=".part", delete=False) as out:
                    staged = Path(out.name)
                    out.write(data)
                try:
                    staged.replace(path)
                finally:
                    staged.unlink(missing_ok=True)
                return len(data)
            except (OSError, URLError):
                if attempt == 2:
                    raise
                time.sleep(1 + attempt)

    with ThreadPoolExecutor(max_workers=4) as pool:
        sizes = list(pool.map(one, [(r,e) for r in roster for e in "abcde"]))
    print(f"{len(roster)} originals x 5 versions present; {sum(sizes)} new bytes", flush=True)

def linearize(u):
    return np.where(u <= 0.04045, u / 12.92, ((u + 0.055) / 1.055) ** 2.4)


def encode(u):
    return np.where(u <= 0.0031308, 12.92 * u, 1.055 * u ** (1.0 / 2.4) - 0.055)


def lightness(y):
    return np.where(y > (6/29)**3, 116*np.cbrt(y)-16, y*(29/3)**3)


def rgb_image(path):
    with Image.open(path) as im:
        icc = im.info.get("icc_profile")
        im = ImageOps.exif_transpose(im)
        if icc:
            im = ImageCms.profileToProfile(im, ImageCms.ImageCmsProfile(io.BytesIO(icc)), ImageCms.createProfile("sRGB"),
                                          outputMode="RGB")
        else:
            im = im.convert("RGB")
        return im.copy(), bool(icc)


def features(rgb):
    luma = rgb @ [0.2126, 0.7152, 0.0722]
    p10, p90 = np.quantile(luma, [0.1, 0.9])
    high, low = rgb.max(axis=-1), rgb.min(axis=-1)
    sat = ((high-low)/np.maximum(high, 1e-8)).mean()
    return np.array([1, luma.mean(), p10, p90, p90-p10, (luma > 0.9).mean(),
                     (rgb[..., 0]-rgb[..., 2]).mean(), sat])


def tone_quantiles(im):
    # Scalar sRGB-equivalent grey derived from true linear luminance after ICC conversion.
    y = linearize(np.asarray(im, dtype=float) / 255) @ [0.2126, 0.7152, 0.0722]
    return encode(np.quantile(y, QUANTILES))


def render(q, controls):
    bright, contrast = np.moveaxis(np.asarray(controls, dtype=float), -1, 0)
    u = np.clip(q * np.exp2(0.45 * bright[..., None]), 0, 1)
    grey = np.clip((u-0.5)*(1+0.6*contrast[..., None])+0.5, 0, 1)
    return lightness(linearize(grey))


@dataclass
class Sample:
    row: dict
    x: np.ndarray
    q: np.ndarray
    target: np.ndarray
    y: np.ndarray
    signature: np.ndarray

    @property
    def category(self):
        return self.row["topic"], self.row["light"]


def load_images(bank, cache, roster=None, raw_previews=None):
    samples = []
    profile_count = 0
    different_size = 0
    for row in records(bank) if roster is None else roster:
        src = filename(cache,row,"c") if raw_previews is None else raw_previews / row["id"] / "grounding" / "000000.jpg"
        im, has_profile = rgb_image(src)
        if raw_previews is not None:
            im.thumbnail((150,150), Image.Resampling.LANCZOS)
        profile_count += has_profile
        x = features(np.asarray(im.resize((32, 32), Image.Resampling.BOX), float) / 255)
        q = tone_quantiles(im)
        candidates = render(q, GRID)
        known = []
        for expert in EXPERTS:
            target_im, has_profile = rgb_image(filename(cache, row, expert))
            profile_count += has_profile
            if target_im.size != im.size:
                different_size += 1
            known.append(render(tone_quantiles(target_im), [0, 0]))
        target = np.stack(known)
        loss = np.abs(target[:, None, :] - candidates[None, :, :]).mean(axis=2)
        # A tied solution uses the smaller edit.
        best = (loss + 1e-9 * np.square(GRID).sum(axis=1)).argmin(axis=1)
        sig = np.asarray(im.resize((16, 16), Image.Resampling.BOX), dtype=float) / 255
        samples.append(Sample(row, x, q, target, GRID[best], sig))
    return samples, profile_count, different_size


def capture_name(row):
    stem = PurePosixPath(urlsplit(row["thumb"]).path).stem.split("-", 1)[1].lower()
    name = re.fullmatch(r"(.+?)(\d+)", stem)
    return (name[1], int(name[2])) if name and len(name[2]) >= 3 else (None, None)


def group_sources(samples):
    # Conservative when tag aliases, nearly identical views or nearby file counters are visible.
    labels = np.arange(len(samples))
    for i, a in enumerate(samples):
        for j, b in enumerate(samples[:i]):
            a_sha = a.row.get("source_sha256")
            matches = a.row["raw"] == b.row["raw"] or (a_sha and a_sha == b.row.get("source_sha256"))
            near = np.abs(a.signature - b.signature).mean() < 0.025
            pa, na = capture_name(a.row)
            pb, nb = capture_name(b.row)
            same_counter = pa is not None and pa == pb and abs(na-nb) <= 10
            if matches or near or same_counter:
                labels[labels == labels[i]] = labels[j]
    return labels


def folds(groups, count, seed):
    unique, sizes = np.unique(groups, return_counts=True)
    count = min(len(unique), count)
    rng = np.random.default_rng(seed)
    pairs = list(zip(unique, sizes))
    rng.shuffle(pairs)
    pairs.sort(key=lambda p: -p[1])
    bins = [[] for _ in range(count)]
    totals = np.zeros(count, dtype=int)
    for group, n in pairs:
        chosen = int(totals.argmin())
        bins[chosen].append(group)
        totals[chosen] += n
    return [np.flatnonzero(np.isin(groups, ids)) for ids in bins]


class OnlineRidge:
    def __init__(self, n_features=8, n_outputs=2):
        self.P = np.eye(n_features) / 2.2
        self.W = np.zeros((n_features, n_outputs))

    def update(self, x, y, weight=1.0):
        x, y = np.asarray(x), np.asarray(y)
        if (x.shape != (self.W.shape[0],) or y.shape != (self.W.shape[1],) or
                not np.isfinite(x).all() or not np.isfinite(y).all() or
                not np.isfinite(weight) or not (0 < weight <= 1) or (abs(y) > 0.8).any()):
            return False
        px = self.P @ x
        gain = px / (1/weight + x @ px)
        self.W += np.outer(gain, y - x @ self.W)
        self.P -= np.outer(gain, px)
        return True

    def predict(self, x):
        x = np.asarray(x)
        if x.shape != (self.W.shape[0],) or not np.isfinite(x).all():
            return np.zeros(self.W.shape[1])
        h = x @ self.P @ x
        return np.clip((x @ self.W) / (1 + 0.35*h), -0.8, 0.8)


def center_fit(x, y, w):
    w = np.asarray(w)
    mu = np.average(x[:, 1:], axis=0, weights=w)
    sd = np.sqrt(np.average((x[:, 1:]-mu)**2, axis=0, weights=w)).clip(0.04, None)
    z = ((x[:, 1:] - mu) / sd).clip(-3, 3)
    zmu = np.average(z, axis=0, weights=w)
    ymu = np.average(y, axis=0, weights=w)
    q = z - zmu
    coefs = np.linalg.solve(q.T @ (w[:,None]*q) + 8*np.eye(q.shape[1]),
                            q.T @ (w[:,None]*(y-ymu)))
    return mu, sd, zmu, ymu, coefs


def project_controls(q, desired_lstar):
    available = render(q, GRID)
    score = np.abs(available-desired_lstar).mean(axis=-1) + 1e-9*np.square(GRID).sum(axis=1)
    return GRID[score.argmin()]


def base_predictions(samples, groups, train, val, e, include_new=True):
    shape = (len(val), 2)
    if not len(train):
        return {p:np.zeros(shape) for p in (BASE+EXPLORATORY if include_new else BASE)}
    if set(groups[train]) & set(groups[val]):
        raise ValueError("Overlapping train and evaluation source groups")
    freq = Counter(groups[train])
    weights = np.array([1/freq[groups[i]] for i in train])
    x = np.stack([samples[i].x for i in train])
    y = np.stack([samples[i].y[e] for i in train])
    defaults = np.average(y, axis=0, weights=weights)
    sums = defaultdict(lambda: np.zeros(2))
    counts = Counter()
    ridge = OnlineRidge()
    for i, xi, yi, w in zip(train, x, y, weights):
        k = samples[i].category
        sums[k] += w * yi
        counts[k] += w
        ridge.update(xi, yi, w)
    mu, sd, zmu, ymu, coefs = center_fit(x, y, weights)
    eval_x = np.stack([samples[i].x for i in val])
    z = ((eval_x[:,1:]-mu)/sd).clip(-3,3)
    keys = [samples[i].category for i in val]
    pred = {
        "input_unchanged":np.zeros(shape),
        "global_mean":np.tile(defaults, (len(val),1)),
        "category_light":np.stack([(sums[k]+3*defaults)/(counts[k]+3) for k in keys]),
        "online_ridge":np.stack([ridge.predict(xi) for xi in eval_x]),
        "centered_ridge":np.clip((z-zmu) @ coefs + ymu,-0.8,0.8),
    }
    if include_new:
        pred["half_strength_ridge"] = 0.5 * pred["online_ridge"]
        quantile_shift = np.stack([samples[i].target[e] - render(samples[i].q,[0,0]) for i in train])
        mu, sd, zmu, avg_shift, coefs = center_fit(x,quantile_shift,weights)
        expected = (z-zmu) @ coefs + avg_shift
        for name,delta in (("mean_lstar_residual",np.tile(avg_shift,(len(val),1))),
                           ("quantile_residual_ridge",expected)):
            pred[name] = np.stack([project_controls(samples[i].q,render(samples[i].q,[0,0])+shift)
                                   for i,shift in zip(val,delta)])
    return pred


def losses(samples, val, expert_idx, pred):
    q = np.stack([samples[i].q for i in val])
    actual = np.stack([samples[i].target[expert_idx] for i in val])
    return np.abs(render(q, pred)-actual).mean(axis=1)


def choose_policy(samples, groups, train, e):
    # Predefined simplicity order, one-standard-error selection on outer-training scenes only.
    order = BASE
    if len(set(groups[train])) < 4:
        return "input_unchanged"
    group_loss = defaultdict(list)
    for rel_val in folds(groups[train], 4, SEED+1):
        val = train[rel_val]
        sub = np.setdiff1d(train, val)
        for name, p in base_predictions(samples, groups, sub, val, e, include_new=False).items():
            loss = losses(samples, val, e, p)
            for g in np.unique(groups[val]):
                group_loss[name].append(loss[groups[val] == g].mean())
    avg = {name: np.mean(v) for name,v in group_loss.items()}
    best = min(avg, key=avg.get)
    # A paired standard error accounts for the same sources across the candidate models.
    for candidate in order:
        gap = np.array(group_loss[candidate]) - np.array(group_loss[best])
        if gap.mean() <= gap.std(ddof=1) / math.sqrt(len(gap)) + 1e-12:
            return candidate
    return best

def round4(x):
    return round(float(x), 4)


def summarize_losses(by_method, groups):
    unique = np.unique(groups)
    rng = np.random.default_rng(SEED)
    resamples = rng.integers(len(unique), size=(4000, len(unique)))
    cluster = {k: np.stack([v[groups == g].mean(axis=0) for g in unique]) for k,v in by_method.items()}
    ref = cluster["input_unchanged"]
    summary = {}
    for name, a in cluster.items():
        gain = (ref-a).mean(axis=1)
        interval = np.quantile(gain[resamples].mean(axis=1), [0.025,0.975])
        vs_fixed = (cluster["global_mean"]-a).mean(axis=1)
        summary[name] = {"group_mean_error_Lstar":round4(a.mean()), "gain_vs_input":round4(gain.mean()),
                         "paired_source_bootstrap_95pct":list(map(round4, interval)),
                         "gain_vs_global_mean":round4(vs_fixed.mean()),
                         "paired_vs_global_mean_95pct":list(map(round4,np.quantile(vs_fixed[resamples].mean(axis=1),[0.025,0.975]))),
                         "expert_group_fraction_worse_by_1_Lstar":round4(((a-ref) > 1).mean()),
                         "expert_group_fraction_improved_by_1_Lstar":round4(((ref-a) > 1).mean()),
                         "p90_worsening_Lstar":round4(np.quantile(np.maximum(a-ref,0), 0.9)),
                         "mean_by_expert":dict(zip(EXPERTS, map(round4,a.mean(axis=0))))}
    return summary


def timing(samples):
    model = OnlineRidge()
    for s in samples:
        model.update(s.x, s.y[0])
    predict_us, update_us, feature_us = [], [], []
    for k in range(1050):
        row = samples[k % len(samples)]
        start = time.perf_counter_ns()
        model.predict(row.x)
        middle = time.perf_counter_ns()
        model.update(row.x, row.y[0])
        end = time.perf_counter_ns()
        # Same 32x32 feature kernel, excluding image sampling, decode and GPU/IPC transport.
        inp = np.repeat(np.repeat(row.signature,2,axis=0),2,axis=1)
        tick = time.perf_counter_ns()
        features(inp)
        finish = time.perf_counter_ns()
        if k >= 50:
            predict_us.append((middle-start)/1000)
            update_us.append((end-middle)/1000)
            feature_us.append((finish-tick)/1000)
    return {k:dict(zip(("p50","p95"),map(round4,np.percentile(v,[50,95]))))
            for k,v in [("32x32_input_scene_stats_us",feature_us),("ridge_predict_us",predict_us),
                        ("ridge_update_us",update_us)]}


def evaluate(bank, cache):
    samples, managed, size_difference = load_images(bank, cache)
    groups = group_sources(samples)
    scenes = np.arange(len(samples))
    outer = folds(groups, 5, SEED)
    chosen = defaultdict(Counter)
    result = {k:np.zeros((len(samples),4)) for k in (*PROBES,"oracle_grid")}
    curves = {n:{k:np.zeros((len(samples),4)) for k in PROBES[:-1]} for n in (3,12)}
    for f, val in enumerate(outer):
        train = np.setdiff1d(scenes, val)
        train_groups = np.random.default_rng(SEED+f).permutation(np.unique(groups[train]))
        for e, expert in enumerate(EXPERTS):
            pred = base_predictions(samples,groups,train,val,e)
            selected = choose_policy(samples,groups,train,e)
            chosen[expert][selected] += 1
            pred["nested_selector"] = pred[selected]
            pred["oracle_grid"] = np.stack([samples[i].y[e] for i in val])
            for name,p in pred.items():
                result[name][val,e] = losses(samples,val,e,p)
            for n in curves:
                few = train[np.isin(groups[train],train_groups[:n])]
                for name,p in base_predictions(samples,groups,few,val,e).items():
                    curves[n][name][val,e] = losses(samples,val,e,p)
    errors = summarize_losses(result, groups)
    sparse = {n:{k:v["group_mean_error_Lstar"] for k,v in summarize_losses(res,groups).items()}
              for n,res in curves.items()}
    unique,counts = np.unique(groups,return_counts=True)
    return {"protocol":"heldout-historical-expert-tones-v1","data":"MIT-Adobe FiveK human expert thumbnails",
            "input":"expert C rendering","targets":list(EXPERTS),"images":len(samples),"expert_target_pairs":len(samples)*4,
            "icc_managed_images":managed,"pairs_with_different_dimensions":size_difference,
            "independent_groups":len(unique),"largest_group":int(counts.max()),"outer_fold_sizes":[len(v) for v in outer],
            "annotated_category_light_cells":len({s.category for s in samples}),
            "grid_boundary_fraction":round4(np.any(np.isclose(np.abs(np.stack([s.y for s in samples])),0.8),axis=2).mean()),
            "scores":errors,"selection_by_expert":{k:dict(v) for k,v in chosen.items()},
            "learning_curve_mean_error_Lstar_by_independent_training_groups":sparse,
            "local_kernel_latency":timing(samples)}


def self_test():
    rng = np.random.default_rng(8)
    x, y = rng.normal(size=(27,8)), rng.uniform(-0.7,0.7,(27,2))
    weights = rng.uniform(0.1,1,len(x))
    model = OnlineRidge()
    for xi,yi,w in zip(x,y,weights):
        model.update(xi,yi,w)
    mat = 2.2*np.eye(8) + x.T @ (weights[:,None]*x)
    assert np.allclose(model.W,np.linalg.solve(mat,x.T @ (weights[:,None]*y)),atol=1e-11)
    assert np.allclose(model.P,np.linalg.inv(mat),atol=1e-11)
    assert not OnlineRidge().predict(x[0]).any()
    raw = np.linspace(0,1,20)
    assert np.allclose(render(raw,[0,0]),lightness(linearize(raw)),atol=1e-11)
    assert np.allclose(encode(linearize(raw)),raw)
    assert np.all(np.diff(render(raw,GRID),axis=1) >= -1e-11)
    groups = np.array([0,0,1,2,3,3,4,5,6])
    fs = folds(groups,4,SEED)
    assert sorted(np.concatenate(fs)) == list(range(len(groups)))
    assert all(not set(groups[a]) & set(groups[b]) for i,a in enumerate(fs) for b in fs[:i])
    try:
        base_predictions([],groups,[0],[1],0)
    except ValueError:
        pass
    else:
        raise AssertionError("Accepted train-test group overlap")
    assert np.max(abs(model.predict(np.full(8,10000.0)))) < 0.001
    before = model.P.copy(), model.W.copy()
    for bad_x,bad_y,bad_w in [(np.full(8,np.nan),y[0],1), (x[0],np.full(2,1.2),1),
                               (x[0],np.full(2,np.inf),1), (x[0],y[0],0), (x[0],y[0],2)]:
        assert not model.update(bad_x,bad_y,bad_w)
    assert np.array_equal(before[0],model.P) and np.array_equal(before[1],model.W)
    assert not model.predict(np.full(8,np.inf)).any()
    print("Passed ridge/batch agreement, neutral cold start, greyscale round trips, monotonic controls, group isolation, far-context contraction, invalid-input fallback and atomic rejection.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bank",type=Path,default=BANK)
    parser.add_argument("--cache",type=Path,default=CACHE)
    parser.add_argument("--fetch",action="store_true")
    parser.add_argument("--output",type=Path)
    parser.add_argument("--self-test",action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
    else:
        if args.fetch:
            fetch(args.bank,args.cache)
        result = evaluate(args.bank,args.cache)
        body = json.dumps(result,indent=2,allow_nan=False)+"\n"
        if args.output:
            args.output.write_text(body,encoding="utf-8")
        print(body,end="")




