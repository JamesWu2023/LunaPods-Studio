"""Locked follow-up panel for human expert tone transfer and RAW-domain controls."""
from __future__ import annotations

import argparse
import json
import urllib.request
from collections import Counter
from pathlib import Path, PurePosixPath
from urllib.parse import urlsplit

import numpy as np

from evaluate_fivek_tone import (
    BANK, CACHE, EXPERTS, BASE, EXPLORATORY, SEED, records, fetch, load_images, group_sources, folds,
    base_predictions, losses, summarize_losses
)


def external_manifest(bank, cache, download):
    expanded = bank.parent / "expanded"
    rows = list(json.loads((expanded / "sources/fivek-citations.json").read_text(encoding="utf-8")).values())
    staged = {r["id"]: r for suite in ("expanded","expanded-retest")
              for r in json.loads((bank.parent/suite/"staged.json").read_text(encoding="utf-8"))
              if r["dataset"] == "fivek"}
    legal = "https://data.csail.mit.edu/graphics/fivek/legal/"
    terms = {}
    for holder in ("Adobe","AdobeMIT"):
        list_file = cache / ("files"+holder+".txt")
        if download and not list_file.exists():
            with urllib.request.urlopen(legal+list_file.name,timeout=30) as response:
                list_file.write_bytes(response.read(150_000))
        for slug in list_file.read_text(encoding="utf-8-sig").splitlines():
            terms[slug.strip()] = legal+"License"+holder+".txt"
    for row in rows:
        ident = row["id"]
        slug = PurePosixPath(urlsplit(row["raw"]).path).stem
        row["license_url"] = terms[slug]
        row["source_sha256"] = staged[ident]["source_sha256"]
        if row["subject"] == "person(s)":
            row["topic"] = {"portrait":"Portraits","environment":"People and place"}.get(staged[ident]["stratum"],"People and place" if row["location"] == "outdoors" else "Portraits")
        elif row["subject"] == "man-made object":
            row["topic"] = "Objects and still life"
        else:
            row["topic"] = "Nature and wildlife"
    if download:
        fetch(bank,cache,rows)
    return rows


def compare(samples, groups, splits, evaluation):
    methods = BASE + EXPLORATORY
    n = len(samples)
    scores = {k:np.full((n,4),np.nan) for k in (*methods,"oracle_grid")}
    for train,val in splits:
        for e in range(len(EXPERTS)):
            pred = base_predictions(samples,groups,train,val,e)
            pred["oracle_grid"] = np.stack([samples[i].y[e] for i in val])
            for k,p in pred.items():
                scores[k][val,e] = losses(samples,val,e,p)
    for values in scores.values():
        if not np.isfinite(values[evaluation]).all():
            raise ValueError("Unscored held-out photo")
    return summarize_losses({k:v[evaluation] for k,v in scores.items()}, groups[evaluation])


def evaluate(bank,cache,download):
    roster = external_manifest(bank,cache,download)
    first,_,_ = load_images(bank,cache)
    second,_,_ = load_images(bank,cache,roster)
    raw,_,_ = load_images(bank,cache,roster,raw_previews=bank.parent/"staged")
    all_scenes = first+second
    groups = group_sources(all_scenes)
    train = np.arange(len(first))
    candidates = np.arange(len(train),len(all_scenes))
    val = candidates[~np.isin(groups[candidates],groups[train])]
    if not len(val):
        raise ValueError("No separate external photo sources")
    keep = val-len(first)
    c = compare(all_scenes,groups,[(train,val)],val)
    # Compare the same 49-scene panel under its DNG-derived starting image.
    # Source partitions come from comparable expert-C images for burst/duplicate checks.
    dg = groups[len(first):]
    dd = [keep[i] for i in folds(dg[keep],5,SEED)]
    raw_scores = compare(raw,dg,[(np.setdiff1d(keep,v),v) for v in dd],keep)
    # Reusing learned C->expert controls directly on a neutral RAW development is domain shift.
    shift = compare(first+raw, groups, [(train,val)], val)
    return {"protocol":"fivek-external-confirmation-v1","methods_frozen_before_external_scoring":list(BASE+EXPLORATORY),
            "training_C_sources":len(train),"external_source_candidates":len(second),
            "external_sources_scored":len(val),"external_groups_scored":len(np.unique(groups[val])),
            "expert_targets":list(EXPERTS),"exact_id_overlap":len({s.row["id"] for s in first} & {s.row["id"] for s in second}),
            "excluded_crosspanel_group_members":len(candidates)-len(val),
            "designed_test_C_to_expert":c,"domain_shift_C_training_to_RAW_inference":shift,
            "within_RAW_fivefold_inductive":raw_scores,"raw_fold_sizes":[len(v) for v in dd],
            "strata":dict(Counter(second[i].category[0] for i in keep))}


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bank",type=Path,default=BANK)
    parser.add_argument("--cache",type=Path,default=CACHE)
    parser.add_argument("--fetch",action="store_true")
    parser.add_argument("--output",type=Path)
    args=parser.parse_args()
    report=evaluate(args.bank,args.cache,args.fetch)
    body=json.dumps(report,indent=2,allow_nan=False)+"\n"
    if args.output:
        args.output.write_text(body,encoding="utf-8")
    print(body,end="")

