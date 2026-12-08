"""Plot held-out FiveK accuracy versus severe over-edits from saved outcome statistics."""
import argparse
import json
from pathlib import Path
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.ticker import PercentFormatter


def plot(path):
    obj = json.loads((Path(__file__).parent / "fivek-external-summary.json").read_text())
    rows = [("global_mean", "Expert's fixed recipe"), ("online_ridge", "Online ridge"),
            ("centered_ridge", "Centred ridge"), ("quantile_residual_ridge", "Quantile residual ridge")]
    fig, (a, b) = plt.subplots(1,2,figsize=(7.0,2.05),gridspec_kw={"width_ratios":[1.45,1.]})
    fig.subplots_adjust(left=.205,right=.97,bottom=.25,top=.76,wspace=.28)
    for i,(key,_) in enumerate(rows):
        row=obj["within_RAW_fivefold_inductive"][key]
        gain=row["gain_vs_global_mean"]
        lo,hi=row["paired_vs_global_mean_95pct"]
        colour="#176e6c" if i==3 else "#293a44"
        a.errorbar(gain,i,xerr=[[gain-lo],[hi-gain]],fmt="o",lw=1.5,capsize=3,markersize=4.8,color=colour,zorder=3)
        rate=100*row["expert_group_fraction_worse_by_1_Lstar"]
        b.hlines(i,0,rate,color=colour,lw=1.6)
        b.plot(rate,i,"o",color=colour,ms=4.8)
        b.text(rate+.9,i,f"{rate:.1f}%",va="center",fontsize=8,color=colour)
    a.set_yticks(range(4),[label for _,label in rows])
    b.set_yticks(range(4),[])
    a.set_title("(a) Gain over the fixed recipe",loc="left",fontsize=10,fontweight="semibold")
    b.set_title("(b) Worse than untouched",loc="left",fontsize=10,fontweight="semibold")
    a.axvline(0,color="#7A858A",lw=.85,linestyle="--")
    a.set_xlim(-.55,1.4)
    a.set_xticks([-.5,0,.5,1])
    a.set_xlabel("Mean lightness error reduction (L*)",fontsize=8)
    b.set_xlim(0,26)
    b.set_xticks([0,10,20])
    b.xaxis.set_major_formatter(PercentFormatter(100,decimals=0))
    b.set_xlabel("Revisions >1 L* worse than input",fontsize=8)
    for ax in (a,b):
        ax.set_ylim(3.65,-.65)
        ax.set_axisbelow(True)
        ax.grid(axis="x",color="#dce2e3",linewidth=.6)
        ax.tick_params(axis="both",length=0,labelsize=8,colors="#293a44")
        for side in ("top","left","right"):
            ax.spines[side].set_visible(False)
        ax.spines["bottom"].set_color("#b2bdbd")
    fig.savefig(path,format="pdf",metadata={"Title":"My Look on unseen expert edits"})
    plt.close(fig)

if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination",type=Path)
    plot(parser.parse_args().destination)
