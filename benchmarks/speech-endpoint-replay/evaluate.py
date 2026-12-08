"""Offline, source-separated endpoint replay with known near-end and playback schedules."""
from __future__ import annotations
import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass
import json
from pathlib import Path
import struct
import sys
import time

import numpy as np

HERE = Path(__file__).resolve().parent
WS = HERE.parents[1]
RATE, FRAME = 16000, 320
POLICIES = ("180","600","800","two_stage","raw_600")
SEED = 20261203


def decode(path):
    """Read PCM16 or float32 WAV, mono or interleaved, including 24-kHz project fixtures."""
    data = path.read_bytes()
    if data[:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise ValueError("Invalid RIFF")
    offset = 12
    while offset+8 <= len(data):
        kind = data[offset:offset+4]
        n = int.from_bytes(data[offset+4:offset+8],"little")
        body = data[offset+8:offset+8+n]
        if kind == b"fmt ":
            fmt,channels,sr,_,_,bits = struct.unpack("<HHIIHH",body[:16])
        if kind == b"data":
            if (fmt,bits) == (1,16):
                x = np.frombuffer(body,"<i2").astype(float)/32768
            elif (fmt,bits) == (3,32):
                x = np.frombuffer(body,"<f4").astype(float)
            else:
                raise ValueError(f"Unsupported WAV encoding {fmt}, {bits}")
            x = x.reshape(-1,channels).mean(axis=1)
            if sr != RATE:
                # Fixed input preprocessing; VAD and policy receive none of its future labels.
                x = np.interp(np.arange(round(len(x)*RATE/sr))*sr/RATE,np.arange(len(x)),x)
            return x.astype(np.float32)
        offset += 8+n+(n%2)
    raise ValueError("Missing waveform")


def trim(x):
    n = len(x)//160
    rms = np.sqrt(np.mean(np.square(x[:160*n].reshape(n,160)),axis=1))
    idx = np.flatnonzero(rms > max(np.quantile(rms,0.95)*0.045, 0.0005))
    if not idx.size or idx[-1]-idx[0] < 15:
        raise ValueError("Cannot anchor acoustic clip boundaries")
    return x[160*idx[0]:160*(idx[-1]+1)]


def centered_level(x, db):
    p = np.sqrt(np.mean(x*x))
    return np.clip(x * (10.0**(db/20)/max(p,1e-7)), -0.9,0.9).astype(np.float32)


def ms(x):
    return int(round(1000*len(x)/RATE))


def zeros(ms):
    return np.zeros(ms*16,dtype=np.float32)


def sections(src):
    src = trim(src)
    whole = trim(src[:min(len(src),6*RATE)])
    # Two voiced excerpts from the same recorded utterance, separated by an exact imposed gap.
    half = len(whole)//2
    a = trim(whole[max(0, half-14560):half])
    b = trim(whole[half:min(len(whole),half+18080)])
    return whole,a,b


@dataclass
class Fixture:
    scenario: str
    mic: np.ndarray
    ref: np.ndarray
    spans: list
    gap_start: int | None = None
    continuation: int | None = None


def fixtures(src, far, serial):
    whole,a,b = sections(src)
    _,fa,fb = sections(far)
    for idx,(name,gap,level,noise) in enumerate([
        ("plain",None,-23,-60), ("pause_320",320,-23,-58), ("pause_650",650,-23,-58),
        ("pause_1000",1000,-23,-58), ("quiet",None,-43,-54),
        ("two_turns_1000",1000,-23,-58), ("barge_single_path",None,-29,-58),
        ("barge_multipath",None,-35,-52), ("playback_only",None,-23,-58),
        ("noise_only",None,-23,-43), ("barge_reflective",None,-35,-52),
        ("playback_only_reflective",None,-23,-54)]):
        # Exactly identical acoustics for a within-command pause or a new command after one second.
        noise_id = 3 if name=="two_turns_1000" else idx
        rng = np.random.default_rng(SEED+serial*43+noise_id)
        echo = name.startswith("barge") or name.startswith("playback_only")
        user_start = 820 if echo else 360
        if gap is None:
            speech = centered_level(whole,level)
            spans = [(user_start,user_start+ms(speech))]
            pause_start = resume = None
        else:
            a1,b1 = centered_level(a,level),centered_level(b,level)
            speech = np.concatenate([a1,zeros(gap),b1])
            pause_start = user_start+ms(a1)
            resume = pause_start+gap
            spans = ([(user_start,pause_start),(resume,resume+ms(b1))]
                     if name.startswith("two_turns") else [(user_start,user_start+ms(speech))])
        if name=="noise_only" or name.startswith("playback_only"):
            speech = zeros(2000)
            spans = []
        N = 16*(user_start+ms(speech)+1800)
        N += -N%FRAME
        ref = np.zeros(N,dtype=np.float32)
        if echo:
            phrase = centered_level(np.tile(np.r_[fa,zeros(90),fb],3),-20)
            nchunks = min(len(phrase),int(2.60*RATE),N-1920)
            ref[1920:1920+nchunks] = phrase[:nchunks]
        noise_sig = rng.normal(0,10.0**(noise/20),N).astype(np.float32)
        mic = noise_sig
        if echo:
            delay = 371+13*(serial%20)
            mic[delay:] += 0.38*ref[:-delay]
            if name=="barge_multipath":
                mic[delay+433:] += 0.18*ref[:-(delay+433)]
            if "reflective" in name:
                # Deliberate mismatch to the two-path canceller, including a reflection beyond its delay limit.
                for offset,gain in ((293,0.16),(723,-0.09),(1757,0.06),(2281,0.035)):
                    lag=delay+offset
                    mic[lag:] += gain*ref[:-lag]
        i = user_start*16
        mic[i:i+len(speech)] += speech
        yield Fixture(name,mic,ref,spans,pause_start,resume)


def measure(fixture, events):
    on = [t for kind,t in events if kind=="speech"]
    end = [t for kind,t in events if kind=="commit"]
    tentative = [t for kind,t in events if kind=="provisional"]
    res = Counter(cases=1,turns=len(fixture.spans))
    delays, previews, starts = [], [], []
    if not fixture.spans:
        res["no_user_cases"] = 1
        res["false_activation_cases"] = int(bool(on))
        res["false_dispatch_cases"] = int(bool(end))
        return res,delays,previews,starts
    first = fixture.spans[0][0]
    if fixture.scenario.startswith("barge"):
        res["barge_cases"]=1
        early = any(t<first-60 for t in on)
        res["barge_false_before_user"] = int(early)
        detected = [t for t in on if first-60<=t<=first+350]
        res["barge_detected_350ms_without_false_start"] = int(bool(detected) and not early)
    for j,(a,b) in enumerate(fixture.spans):
        bound = fixture.spans[j+1][0] if j+1 <len(fixture.spans) else float("inf")
        early = [t for t in end if a<=t<b-100]
        late = [t for t in end if b-100<=t<bound]
        started = [t for t in on if a-60<=t<=b]
        if started:
            starts.append(max(0,started[0]-a))
        res["turns_with_start"] += bool(started)
        res["premature_commit_turns"] += bool(early)
        res["no_final_commit_before_next_turn_or_timeout"] += not bool(late)
        if late and started and not early:
            res["intact_turns"] += 1
            dt = max(0,late[0]-b)
            delays.append(dt)
            res["intact_wait_over_800ms"] += dt>800
        tent = [t for t in tentative if b-100<=t<bound]
        if tent:
            previews.append(max(0,tent[0]-b))
    if fixture.scenario.startswith("pause_"):
        res["hesitation_trials"] = 1
        res["cut_in_imposed_pause"] = int(any(fixture.gap_start <=t<fixture.continuation for t in end))
    return res,delays,previews,starts


def run_fixture(f,policy,cancel,latency):
    from stream_endpoint import Endpoint
    model = Endpoint(policy,cancel=cancel)
    events = []
    for i in range(0,len(f.mic),FRAME):
        start = time.perf_counter_ns()
        events.extend(model.feed(f.mic[i:i+FRAME],f.ref[i:i+FRAME]))
        latency.append((time.perf_counter_ns()-start)/1000)
    return measure(f,events)


class Aggregate:
    def __init__(self):
        self.counts=Counter()
        self.delays,self.tent,self.starts=[],[],[]

    def add(self,stats):
        c,d,t,s=stats
        self.counts.update(c)
        self.delays.extend(d)
        self.tent.extend(t)
        self.starts.extend(s)

    def result(self):
        c=dict(sorted(self.counts.items()))
        for name,vals in (("intact_wait_ms",self.delays),("last_phrase_provisional_ms",self.tent),
                          ("detected_start_delay_ms",self.starts)):
            if vals:
                c[name]={"n":len(vals),"p50":round(float(np.percentile(vals,50))),"p95":round(float(np.percentile(vals,95)))}
        return c


def run(panel):
    groups=defaultdict(Aggregate)
    scenarios=defaultdict(Aggregate)
    langs=defaultdict(Aggregate)
    timings=defaultdict(list)
    files=[decode(p) for _,p in panel]
    for i,(lang,_) in enumerate(panel):
        # Playback always comes from another waveform within this panel and language.
        order=[j for j,(l,_) in enumerate(panel) if l==lang]
        j=order[(order.index(i)+1)%len(order)]
        for f in fixtures(files[i],files[j],i):
            for p in POLICIES:
                st=run_fixture(f,p,True,timings[p])
                groups[p].add(st)
                scenarios[p,f.scenario].add(st)
                langs[p,lang].add(st)
            if f.scenario.startswith("barge") or f.scenario.startswith("playback_only"):
                st=run_fixture(f,"two_stage",False,timings["no_reference"])
                scenarios["no_reference",f.scenario].add(st)
    return {"sources":len(panel),"signals":groups["600"].counts["cases"],"counts_by_policy":{k:v.result() for k,v in groups.items()},
            "by_scenario":{p:{s:val.result() for (pp,s),val in scenarios.items() if pp==p}
                           for p in (*POLICIES,"no_reference")},
            "by_language":{p:{l:val.result() for (pp,l),val in langs.items() if pp==p} for p in POLICIES},
            "frame_processing_us_p50_p95":{k:[round(float(o),1) for o in np.percentile(v,[50,95])] for k,v in timings.items()}}


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--cache",type=Path,required=True)
    ap.add_argument("--output",type=Path,required=True)
    args=ap.parse_args()
    sys.path.insert(0,str(args.cache/"python"))
    from stage_public_test import REVISION
    audio=WS/"Windows-Evidence/photography-voice-live"
    rows=[json.loads(s) for s in (audio/"turns.jsonl").read_text(encoding="utf-8-sig").splitlines()]
    commands=[(r["language"],audio/"audio"/f"v2-speech-{r['id']:02}.wav") for r in rows]
    m=json.loads((args.cache/"fleurs/fleurs-manifest.json").read_text())
    if m["revision"]!=REVISION or not all(len(v)==24 for v in m["test"].values()):
        raise ValueError("Invalid public holdout roster")
    public=[(abbr,args.cache/"fleurs"/lang/n) for lang,abbr in (("en_us","en"),("cmn_hans_cn","zh")) for n in m["test"][lang][12:24]]
    result={"protocol":"wp8-causal-endpoint-replay-v1","vad":"webrtcvad-wheels 2.0.14, mode 2, 16kHz/20ms",
            "project_command_panel":run(commands),"independent_fleurs_test":run(public)}
    args.output.write_text(json.dumps(result,indent=2,allow_nan=False)+"\n",encoding="utf-8")
    print("Saved grouped measurements and paired playback tests for 12 project fixtures and 24 unseen public recordings.")


if __name__=="__main__":
    main()

