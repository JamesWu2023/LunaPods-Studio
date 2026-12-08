"""Source-held-out virtual preference comparisons; does not read individual survey responses."""
from __future__ import annotations
import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass
import json
from pathlib import Path

import numpy as np

from evaluate_fivek_external import external_manifest
from evaluate_fivek_tone import BANK, CACHE, EXPERTS, SEED, center_fit, group_sources, load_images, render

EDITS = np.array([(0,0),(.45,0),(-.45,0),(0,.5),(0,-.5),(.35,-.35),(-.35,.35)])
PAIRS = ((0,1),(0,2),(0,3),(0,4),(1,2),(3,4),(5,6))
BUDGETS = (1,3,5)
N_SEEDS = 36
NEUTRAL_MARGIN = 0.65
TEMPERATURE = 1.0


@dataclass
class Design:
    groups: np.ndarray
    group_weight: np.ndarray
    cells: list
    recipes: np.ndarray
    model_loss: np.ndarray
    real_loss: np.ndarray


def scene_design(train, test, train_groups, test_groups, hidden):
    """Fit priors to training-source target pixels of the other three retouchers only."""
    q = np.stack([s.q for s in train])
    test_q = np.stack([s.q for s in test])
    x = np.stack([s.x for s in train])
    xt = np.stack([s.x for s in test])
    gweights = source_weights(train_groups)
    base_train, base_test = render(q,[0,0]), render(test_q,[0,0])
    pred_train,pred_test = [base_train],[base_test]
    for e in range(len(EXPERTS)):
        if e == hidden:
            continue
        actual = np.stack([s.target[e] for s in train])
        mu,sd,zmu,ymu,coefs = center_fit(x,actual-base_train,gweights)
        for xx,bb,acc in ((x,base_train,pred_train),(xt,base_test,pred_test)):
            z=((xx[:,1:]-mu)/sd).clip(-3,3)
            modeled=np.clip(bb + (z-zmu)@coefs + ymu,0,100)
            acc.append(np.maximum.accumulate(modeled,axis=1))
    def design(samples, groups, quant, estimates):
        looks=np.stack([render(qq,EDITS) for qq in quant])
        models=np.stack(estimates,axis=1)
        model_loss=np.abs(looks[:,:,None,:]-models[:,None,:,:]).mean(axis=-1)
        true=np.stack([s.target[hidden] for s in samples])
        real=np.abs(looks-true[:,None,:]).mean(axis=-1)
        return Design(groups,source_weights(groups),[s.category for s in samples],looks,model_loss,real)
    return design(train,train_groups,q,pred_train),design(test,test_groups,test_q,pred_test)


def source_weights(labels):
    counts=Counter(labels)
    return np.array([1/counts[g] for g in labels])


def recommend(loss, posterior):
    risk=loss@posterior
    best=risk.argmin(axis=-1)
    row=np.arange(len(best))
    gain=loss[:,0,:]-loss[row,best,:]
    support=(gain>0)@posterior
    permitted=(risk[:,0]-risk[row,best]>.50) & (support>=.6)
    return np.where(permitted,best,0)


def probabilities(model_gap):
    # Positive gap favors the first look; logistic measurement noise accounts for uncertain proxy targets.
    def sigmoid(x):
        return 1/(1+np.exp(-np.clip(x,-35,35)))
    a=sigmoid((model_gap-NEUTRAL_MARGIN)/TEMPERATURE)
    b=sigmoid((-model_gap-NEUTRAL_MARGIN)/TEMPERATURE)
    return np.stack((a,b,np.maximum(0,1-a-b)),axis=-1)


@dataclass
class Query:
    source: int
    a: int
    b: int
    likelihood: np.ndarray


def questions(data):
    result=[]
    for i,looks in enumerate(data.recipes):
        for a,b in PAIRS:
            separation=float(np.abs(looks[a]-looks[b]).mean())
            if 1.3<=separation<=10:
                l=probabilities(data.model_loss[i,b,:]-data.model_loss[i,a,:])
                result.append(Query(i,a,b,l))
    return result


def after(posterior, likelihood, answer):
    if answer in ("indifferent","skip"):
        return posterior.copy()
    weights=posterior*likelihood[:,{"a":0,"b":1}[answer]]
    return weights/weights.sum() if weights.sum()>1e-12 else posterior.copy()


def oracle(real_loss,query):
    gap=real_loss[query.source,query.b]-real_loss[query.source,query.a]
    if abs(gap)<=NEUTRAL_MARGIN:
        return "indifferent"
    return "a" if gap>0 else "b"


def proxy_gain(data, posterior, query_list):
    """Expected reduction in future risk on the development source mix; tie keeps existing decision."""
    weights=data.group_weight/data.group_weight.sum()
    rows=np.arange(len(weights))
    base_action=recommend(data.model_loss,posterior)
    base=data.model_loss[rows,base_action,:]
    likelihood=np.stack([q.likelihood for q in query_list])
    result=np.zeros(len(query_list))
    loss=data.model_loss
    # Vectorize all candidate posteriors for both directional answers.
    for answer in (0,1):
        joint=likelihood[...,answer]*posterior[None,:]
        prob=joint.sum(axis=-1)
        posts=joint/np.maximum(prob[:,None],1e-14)
        risk=np.einsum("sah,qh->qsa",loss,posts)
        best=risk.argmin(axis=-1)
        selected=loss[rows[None,:],best,:]
        effect=loss[None,:,0,:]-selected
        positive=np.einsum("qsh,qh->qs",effect>0,posts)
        predicted_gain=risk[:,:,0]-np.take_along_axis(risk,best[...,None],axis=2)[:,:,0]
        best=np.where((predicted_gain>.5)&(positive>=.6),best,0)
        change=base[None,:,:]-loss[rows[None,:],best,:]
        result+=np.einsum("qsh,qh,s->q",change,joint,weights)
    return result


def choose(arm,data,posterior,candidates,rng,cell_order,seen_cells):
    if arm.startswith("active"):
        gains=proxy_gain(data,posterior,candidates)
        idx=int(np.argmax(gains))
        if arm=="active_optional" and gains[idx]<=.10:
            return None
        return candidates[idx]
    if arm=="stratified":
        subset={data.cells[q.source] for q in candidates}
        cell=min((c for c in cell_order if c in subset),key=lambda c:seen_cells[c])
        candidates=[q for q in candidates if data.cells[q.source]==cell]
        seen_cells[cell]+=1
    by_group=defaultdict(list)
    for q in candidates:
        by_group[data.groups[q.source]].append(q)
    groups=sorted(by_group)
    selected=by_group[groups[int(rng.integers(len(groups)))]]
    sources=sorted({q.source for q in selected})
    source=sources[int(rng.integers(len(sources)))]
    choices=[q for q in selected if q.source==source]
    return choices[int(rng.integers(len(choices)))]


def rollout(arm,train,test,seed,maximum=5,oracle_fn=oracle):
    rng=np.random.default_rng(seed)
    cells=sorted(set(train.cells))
    rng.shuffle(cells)
    used,c_seen=set(),Counter()
    answered=Counter()
    posterior=np.ones(train.model_loss.shape[-1])/train.model_loss.shape[-1]
    history={}
    qs=questions(train)
    for budget in range(maximum+1):
        action=recommend(test.model_loss,posterior)
        cost=test.real_loss[np.arange(len(action)),action]
        history[budget]=(cost,action.copy(),answered.copy())
        if budget>=maximum:
            break
        remaining=[q for q in qs if train.groups[q.source] not in used]
        if not remaining:
            history.update({n:history[budget] for n in range(budget+1,maximum+1)})
            break
        q=choose(arm,train,posterior,remaining,rng,cells,c_seen)
        if q is None:
            history.update({n:history[budget] for n in range(budget+1,maximum+1)})
            break
        used.add(train.groups[q.source])
        ans=oracle_fn(train.real_loss,q)
        answered[ans]+=1
        posterior=after(posterior,q.likelihood,ans)
    return history


def cluster_mean(x,groups):
    return np.stack([x[groups==g].mean(axis=0) for g in np.unique(groups)])


def report(cases,groups,unedited):
    rng=np.random.default_rng(SEED)
    n=len(np.unique(groups))
    reboots=rng.integers(n,size=(4000,n))
    all_scores={}
    for (arm,budget),bundle in cases.items():
        # Each expert gets equal weight and each random seed gets equal weight within expert.
        expert_loss=[]; expert_neutral=[]; expert_harm=[]
        ask_count=[]; ties=[]
        for e in range(4):
            versions=bundle[e]
            cost=np.stack([v[0] for v in versions])
            action=np.stack([v[1] for v in versions])
            expert_loss.append(cost.mean(axis=0))
            expert_neutral.append((action==0).mean(axis=0))
            expert_harm.append((cost-unedited[e][None,:]>1).mean(axis=0))
            ask_count.append(np.mean([sum(v[2].values()) for v in versions]))
            ties.append(np.mean([v[2]["indifferent"] for v in versions]))
        out={"loss":cluster_mean(np.stack(expert_loss,axis=1),groups),
             "neutral":cluster_mean(np.stack(expert_neutral,axis=1),groups).mean(),
             "harm":cluster_mean(np.stack(expert_harm,axis=1),groups).mean(),
             "ask_count":ask_count,"ties":ties}
        all_scores[arm,budget]=out
    out={}
    for (arm,budget),v in all_scores.items():
        c=v["loss"]; zero=all_scores["none",0]["loss"]
        reference=all_scores["random",budget]["loss"] if budget else zero
        delta=(zero-c).mean(axis=1); paired=(reference-c).mean(axis=1)
        def ci(diff):
            return [round(float(v),4) for v in np.percentile(diff[reboots].mean(axis=1),[2.5,97.5])]
        out.setdefault(arm,{})[budget]={"mean_Lstar_error":round(float(c.mean()),4),
                  "gain_vs_no_question":round(float(delta.mean()),4),"paired_95_vs_no_question":ci(delta),
                  "gain_vs_random":round(float(paired.mean()),4),"paired_95_vs_random":ci(paired),
                  "no_edit_proportion":round(float(v["neutral"]),4),"worsened_vs_unchanged_over_1":round(float(v["harm"]),4),
                  "mean_asked":round(float(np.mean(v["ask_count"])),3),
                  "mean_indifferent_answers":round(float(np.mean(v["ties"])),3),
                  "gain_vs_no_questions_by_expert":dict(zip(EXPERTS,[round(float(z),3) for z in (zero-c).mean(axis=0)]))}
    return out

def evaluate(bank,cache):
    original,_,_=load_images(bank,cache)
    extra,_,_=load_images(bank,cache,external_manifest(bank,cache,False))
    union=group_sources(original+extra)
    train_g=union[:len(original)]
    indices=np.flatnonzero(~np.isin(union[len(original):],train_g))
    test_g=union[len(original):][indices]
    if set(train_g)&set(test_g):
        raise ValueError("Source groups overlap")
    test=[extra[i] for i in indices]
    cases=defaultdict(lambda:defaultdict(list))
    unedited=[]
    diagnostics={}
    for e in range(4):
        tr,te=scene_design(original,test,train_g,test_g,e)
        unedited.append(te.real_loss[:,0].copy())
        neutral=np.full(4,.25)
        opts=questions(tr)
        gains=proxy_gain(tr,neutral,opts)
        diagnostics[EXPERTS[e]]={"eligible_pairs":len(opts),"best_initial_model_estimated_gain_Lstar":round(float(gains.max()),4)}
        for arm in ("random","stratified","active","active_optional"):
            seeds=range(N_SEEDS) if arm in ("random","stratified") else (0,)
            maximum=1 if arm=="active_optional" else max(BUDGETS)
            for seed in seeds:
                trial=rollout(arm,tr,te,SEED+seed,maximum=maximum)
                if arm=="active" and seed==0:
                    cases["none",0][e].append(trial[0])
                for n in BUDGETS:
                    if n<=maximum:
                        cases[arm,n][e].append(trial[n])
    return {"protocol":"bounded-active-review-v1","fixed_user_targets":list(EXPERTS),
            "development_sources":len(original),"development_source_groups":len(set(train_g)),
            "challenge_sources":len(test),"challenge_source_groups":len(set(test_g)),
            "crosspanel_exclusions":len(extra)-len(test),"random_repetitions":N_SEEDS,
            "label_semantics":"Simulated pair answers from real expert output quantile error; no actual human answers",
            "expert_priors":"Leave target retoucher out; train remaining three only on development images plus neutral hypothesis",
            "initial_design":diagnostics,"by_arm_budget":report(cases,test_g,unedited)}


def self_test():
    probs=probabilities(np.array([-3,-1,0,1,3]))
    assert np.allclose(probs.sum(axis=1),1) and np.all(probs>=0)
    assert np.allclose(probs[:,0],probs[::-1,1])
    posterior=np.array([.2,.3,.4,.1])
    like=probabilities(np.array([-.6,.1,.9,2]))
    assert np.array_equal(after(posterior,like,"skip"),posterior)
    assert np.array_equal(after(posterior,like,"indifferent"),posterior)
    assert after(posterior,like,"a")[-1]>posterior[-1]
    rng=np.random.default_rng(23)
    n=8; g=np.array([1,1,2,3,4,5,6,7])
    looks=np.stack([np.tile(np.arange(7)[:,None],(1,19))*1.5+i for i in range(n)])
    model=rng.uniform(0.01,4,(n,7,4)); real=rng.uniform(0.01,4,(n,7))
    data=Design(g,source_weights(g),[("topic",str(i%3)) for i in range(n)],looks,model,real)
    assert data.group_weight[g==1].sum()==1
    opts=questions(data)
    gains=proxy_gain(data,posterior,opts[:5])
    for q,computed in zip(opts[:5],gains):
        mass=0.0
        rows=np.arange(n)
        before=recommend(model,posterior)
        for y,ans in enumerate(("a","b","indifferent")):
            post=after(posterior,q.likelihood,ans)
            new=recommend(model,post)
            joint=q.likelihood[:,y]*posterior
            mass+=np.average((model[rows,before]-model[rows,new])@joint,weights=data.group_weight)
        assert abs(mass-computed)<1e-10
    seen=[]
    def skip(_,q):
        seen.append(data.groups[q.source])
        return "skip"
    hist=rollout("active",data,data,21,5,oracle_fn=skip)
    assert len(set(seen))==len(seen)==5
    assert np.array_equal(hist[0][0],hist[5][0])
    all_same=np.repeat(model[:,:,:1],4,axis=-1)
    stationary=Design(g,data.group_weight,data.cells,looks,all_same,real)
    opt=rollout("active_optional",stationary,stationary,28,1)
    assert not opt[1][2]
    q=Query(0,0,1,like)
    assert oracle(np.array([[1,1.3]]),q)=="indifferent"
    assert oracle(np.array([[1,2.0]]),q)=="a"
    print("Passed probability symmetry, retained indifference/skip, source budgets, value computation, no-value abstention and oracle direction.")


if __name__=="__main__":
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--cache",type=Path,default=CACHE)
    ap.add_argument("--bank",type=Path,default=BANK)
    ap.add_argument("--output",type=Path)
    ap.add_argument("--self-test",action="store_true")
    args=ap.parse_args()
    if args.self_test:
        self_test()
    else:
        res=evaluate(args.bank,args.cache)
        text=json.dumps(res,indent=2,allow_nan=False)+"\n"
        if args.output:
            args.output.write_text(text,encoding="utf-8")
        print(text,end="")


