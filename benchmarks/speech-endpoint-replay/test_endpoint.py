"""Endpoint regressions with a controlled causal flag sequence and offline annotation checks."""
import argparse
from pathlib import Path
from dataclasses import replace
import sys
import numpy as np


def checks(cache):
    sys.path.insert(0,str(cache/"python"))
    from stream_endpoint import Endpoint, ReferenceCanceller, FRAME
    from evaluate import WS, fixtures, decode, measure
    class FlagVAD:
        def __init__(self,flags):
            self.flags=iter(flags)
        def is_speech(self,pcm,rate):
            return next(self.flags)
    x=(0.1*np.sin(2*np.pi*220*np.arange(FRAME)/16000)).astype(np.float32)
    empty=np.zeros(FRAME,dtype=np.float32)
    en=Endpoint("two_stage",False)
    en.vad=FlagVAD([True]*12+[False]*14+[True]*8+[False]*65)
    events=[]
    for _ in range(99):
        events.extend(en.feed(x,empty))
    assert [tag for tag,_ in events] == ["speech","provisional","resumed","provisional","commit"]
    assert events[-1][1]-34*20==900
    long=Endpoint("two_stage",False)
    long.vad=FlagVAD([True]*910)
    long_events=[e for _ in range(910) for e in long.feed(x,empty)]
    assert any(e[0]=="timeout" for e in long_events) and not any(e[0]=="commit" for e in long_events)
    try:
        en.feed(x[1:],empty)
    except ValueError:
        pass
    else:
        raise AssertionError("Invalid PCM accepted")
    # A known far-end delay is inferred, never supplied to the estimator.
    rng=np.random.default_rng(301)
    ref=rng.normal(0,.08,30*FRAME).astype(np.float32)
    mix=np.zeros_like(ref)
    for lag,gain in ((379,.37),(811,.16)):
        mix[lag:]+=gain*ref[:-lag]
    ec=ReferenceCanceller()
    residue=np.concatenate([ec.process(mix[i:i+FRAME],ref[i:i+FRAME]) for i in range(0,len(ref),FRAME)])
    assert np.mean(residue[10*FRAME:]**2)<0.001*np.mean(mix[10*FRAME:]**2)
    p=WS/"Windows-Evidence/photography-voice-live/audio"
    tests={f.scenario:f for f in fixtures(decode(p/"v2-speech-00.wav"),decode(p/"v2-speech-02.wav"),0)}
    a,b=tests["pause_1000"],tests["two_turns_1000"]
    assert np.array_equal(a.mic,b.mic) and np.array_equal(a.ref,b.ref)
    assert len(a.spans)==1 and len(b.spans)==2
    first=a.spans[0][0]
    trace=[("speech",first+40),("commit",a.gap_start+600),("speech",a.continuation+40),("commit",a.spans[0][1]+600)]
    assert measure(a,trace)[0]["premature_commit_turns"]==1
    assert measure(b,trace)[0]["intact_turns"]==2
    # Identical prefixes yield identical emissions despite distinct futures.
    def head(f):
        en=Endpoint("two_stage"); out=[]
        for i in range(0,16*(a.gap_start+160),FRAME):
            out.extend(en.feed(f.mic[i:i+FRAME],f.ref[i:i+FRAME]))
        return out
    prefix_end=(16*(a.gap_start+160)+FRAME-1)//FRAME*FRAME
    altered=a.mic.copy()
    altered[prefix_end:]=0
    assert not np.array_equal(altered,a.mic)
    assert head(a)==head(replace(a,mic=altered))
    print("Passed causal state transitions, provisional cancellation, input contract, two-path reference recovery, label ambiguity, event scoring and prefix invariance.")


if __name__=="__main__":
    ap=argparse.ArgumentParser()
    ap.add_argument("--cache",type=Path,required=True)
    checks(ap.parse_args().cache)

