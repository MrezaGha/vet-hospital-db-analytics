"""
ClinicOps Operations Dashboard - Paws & Palms Specialty Vet & Surgical Hospital
Owner: Person C (Analytics & QA).  Audience: Practice Manager.

Reads ONLY the eight analytical views (vw_aq1 .. vw_aq8) as the restricted
analyst_user (analyst_role from 04_security.sql). Credentials come from .env,
never from code.

Two modes
  python dashboard.py                 -> writes dashboard.html once (submission export)
  python dashboard.py --serve         -> http://localhost:8050, re-queries the DB on
                                         every page load (live demo: change data, press F5)
Filters (both modes): --months 6|12  --room-type SURGERY_SUITE|EXAM_ROOM|ALL
  In --serve mode the same filters are a form at the top of the page.

If the class template is required, keep the SQL in QUERIES and the figure
builders below; only the rendering shell changes.
"""
import argparse
import html
import os
from datetime import datetime
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

import pandas as pd
import plotly.graph_objects as go
from plotly.offline import get_plotlyjs
import pymysql
from dotenv import load_dotenv

load_dotenv()

# Reference categorical palette (fixed order, never cycled) + status colours
S = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647"]
CRITICAL = "#d03b3b"
GRID = "#e6e6e6"
TEXT = "#191919"
TEXT2 = "#666666"

QUERIES = {
    "aq1": "SELECT * FROM vw_aq1_room_utilization",
    "aq2": "SELECT * FROM vw_aq2_surgeon_revenue",
    "aq3": "SELECT * FROM vw_aq3_unbilled_medication",
    "aq4": "SELECT * FROM vw_aq4_cancellation_cohorts",
    "aq5": "SELECT * FROM vw_aq5_ar_aging",
    "aq6": "SELECT * FROM vw_aq6_stock_cover ORDER BY reorder_priority",
    "aq7": "SELECT * FROM vw_aq7_revenue_trend ORDER BY month",
    "aq8": "SELECT * FROM vw_aq8_suite_turnaround ORDER BY month",
}


def connect():
    kw = dict(host=os.environ["DB_HOST"], port=int(os.getenv("DB_PORT", "3306")),
              user=os.environ["DB_USER"], password=os.environ["DB_PASSWORD"],
              database=os.getenv("DB_NAME", "clinicops_db"), connect_timeout=10)
    if os.getenv("DB_SSL_CA"):                       # RDS: point to global-bundle.pem
        kw["ssl"] = {"ca": os.environ["DB_SSL_CA"]}
    if os.getenv("DB_SOCKET"):                       # local testing only
        kw.pop("host"); kw["unix_socket"] = os.environ["DB_SOCKET"]
    return pymysql.connect(**kw)


def load():
    with connect() as conn:
        data = {}
        for key, sql in QUERIES.items():
            with conn.cursor() as cur:
                cur.execute(sql)
                cols = [c[0] for c in cur.description]
                df = pd.DataFrame(cur.fetchall(), columns=cols)
            for c in df.columns:                      # DECIMAL -> float
                if df[c].dtype == object:
                    try:
                        df[c] = pd.to_numeric(df[c])
                    except (ValueError, TypeError):
                        pass
            data[key] = df
        with conn.cursor() as cur:
            cur.execute("SELECT CURRENT_USER(), NOW()")
            user, db_now = cur.fetchone()
    return data, user, db_now


def style(fig, title, y_title, height=340):
    fig.update_layout(
        title=dict(text=title, font=dict(size=15, color=TEXT), x=0, xanchor="left"),
        template="plotly_white", height=height, margin=dict(l=60, r=20, t=60, b=50),
        font=dict(family="Inter, Segoe UI, Arial, sans-serif", size=12, color=TEXT2),
        legend=dict(orientation="h", y=-0.2, x=0), hovermode="x unified",
        plot_bgcolor="white", paper_bgcolor="white")
    fig.update_yaxes(title=y_title, gridcolor=GRID, zeroline=False)
    fig.update_xaxes(showgrid=False)
    return fig


def money(x):
    return f"${x/1000:,.1f}K" if abs(x) >= 1000 else f"${x:,.0f}"


def build(data, months, room_type):
    aq1, aq2, aq3, aq4, aq5, aq6, aq7, aq8 = (data[f"aq{i}"] for i in range(1, 9))
    this_m = datetime.now().strftime("%Y-%m")             # AQ-7 includes the running month
    month_list = sorted(m for m in aq7["month"].unique() if m < this_m)[-months:]
    last_m = month_list[-1]

    # ---------------- KPI tiles (most important first) ----------------
    r7 = aq7.set_index("month")
    billed_last = float(r7.loc[last_m, "billed"])
    mom = r7.loc[last_m, "billed_mom_pct"]
    util_last = aq1[(aq1.month == last_m) & (aq1.room_type == "SURGERY_SUITE")]
    suite_util = 100 * util_last.booked_hours.sum() / max(util_last.available_hours.sum(), 1)
    ar60 = float(aq5[aq5.aging_bucket.str[0].isin(["3", "4"])].open_balance.sum())
    holds = int(aq5.clinic_clients_on_br01_hold.max()) if len(aq5) else 0
    low_stock = int(aq6.below_reorder_threshold.sum())
    ctrl = aq3[(aq3.control_class == "Controlled") & (aq3.month.isin(month_list[-3:]))]
    unbilled_ctrl = float(ctrl.value_unbilled.sum())
    mtd = float(r7.loc[this_m, "billed"]) if this_m in r7.index else 0.0
    tiles = [
        (f"Billed revenue, {last_m}", money(billed_last),
         f"{mom:+.1f}% vs previous month" if pd.notna(mom) else "", "AQ-7", False),
        (f"Billed month-to-date, {this_m}", money(mtd), "updates on every page load", "AQ-7", False),
        (f"Surgical suite utilization, {last_m}", f"{suite_util:.0f}%", "booked h / 12 h per suite-day", "AQ-1", False),
        ("Client A/R over 60 days", money(ar60), "all payers, open today", "AQ-5", ar60 > 0),
        ("Clients on BR-01 credit hold", f"{holds}", "invoice >30 days past due", "AQ-5", holds > 0),
        ("Drugs at/below reorder point", f"{low_stock}", "of {} tracked items".format(len(aq6)), "AQ-6", low_stock > 0),
        ("Unbilled controlled drugs, last 3 mo", money(unbilled_ctrl), "dispensed, not on invoice", "AQ-3", unbilled_ctrl > 0),
    ]

    figs = []
    # AQ-7 revenue trend (one axis: USD)
    d7 = aq7[aq7.month.isin(month_list)]
    f = go.Figure()
    f.add_scatter(x=d7.month, y=d7.billed, name="Billed", mode="lines+markers",
                  line=dict(color=S[0], width=2), marker=dict(size=8))
    f.add_scatter(x=d7.month, y=d7.collected, name="Collected (cash)", mode="lines+markers",
                  line=dict(color=S[1], width=2), marker=dict(size=8))
    f.add_scatter(x=d7.month, y=d7.billed_3m_avg, name="Billed, 3-month avg", mode="lines",
                  line=dict(color=TEXT2, width=2, dash="dot"))
    figs.append(("AQ-7", style(f, "Monthly revenue: billed vs collected (USD)", "USD"),
                 "Gap between the lines = cash still owed by clients and insurers."))

    # AQ-1 utilization heatmap (sequential, one hue)
    d1 = aq1[aq1.month.isin(month_list)]
    if room_type != "ALL":
        d1 = d1[d1.room_type == room_type]
    piv = d1.pivot(index="room_number", columns="month", values="utilization_pct").sort_index(ascending=False)
    f = go.Figure(go.Heatmap(z=piv.values, x=piv.columns, y=piv.index, colorscale=[[0, "#eef4fc"], [1, "#0f4a8a"]],
                             zmin=0, zmax=100, colorbar=dict(title="%"), xgap=2, ygap=2,
                             hovertemplate="%{y} %{x}: %{z:.1f}%<extra></extra>"))
    figs.append(("AQ-1", style(f, "Room utilization by month (% of available hours)", ""),
                 "Suites: 08:00-20:00 daily. Exam rooms: 09:00-18:00 Mon-Sat. Cancelled bookings excluded."))

    # AQ-2 surgeon revenue by quarter
    q_keep = sorted(aq2.quarter.unique())[-max(2, months // 3):]
    d2 = aq2[aq2.quarter.isin(q_keep)]
    f = go.Figure()
    for i, (name, g) in enumerate(sorted(d2.groupby("surgeon"), key=lambda t: t[0])):
        f.add_bar(x=g.quarter, y=g.revenue, name=name, marker_color=S[i % 8],
                  customdata=g[["revenue_rank", "revenue_per_surgical_hour"]],
                  hovertemplate=name + ": $%{y:,.0f} (rank %{customdata[0]}, $%{customdata[1]:,.0f}/surgical h)<extra></extra>")
    f.update_layout(barmode="group", bargap=0.25, bargroupgap=0.05)
    figs.append(("AQ-2", style(f, "Revenue by surgeon and quarter (USD, treatment invoices)", "USD"),
                 "Current quarter is partial. Hover shows rank and revenue per surgical hour."))

    # AQ-3 leakage % controlled vs non-controlled
    d3 = aq3[aq3.month.isin(month_list)].groupby(["month", "control_class"], as_index=False)[
        ["value_dispensed", "value_unbilled"]].sum()
    d3["leak"] = 100 * d3.value_unbilled / d3.value_dispensed
    f = go.Figure()
    for i, cls in enumerate(["Controlled", "Non-controlled"]):
        g = d3[d3.control_class == cls]
        f.add_scatter(x=g.month, y=g.leak, name=cls, mode="lines+markers",
                      line=dict(color=S[i], width=2), marker=dict(size=8))
    figs.append(("AQ-3", style(f, "Unbilled medication value (% of dispensed value)", "%"),
                 "Dispensed on a discharged case but missing from its invoice (CH-2)."))

    # AQ-4 cancellation rate by lead time
    d4 = aq4[aq4.booking_month.isin(month_list)]
    f = go.Figure()
    for i, (b, g) in enumerate(sorted(d4.groupby("lead_time_bucket"))):
        f.add_scatter(x=g.booking_month, y=g.cancel_rate_pct, name="Lead time " + b[3:], mode="lines+markers",
                      line=dict(color=S[i], width=2), marker=dict(size=8))
    figs.append(("AQ-4", style(f, "Cancellation rate by booking month and lead time (%)", "%"),
                 "Cohort = month the booking was made. Late (<24 h) cancellations carry the $75 BR-08 fee."))

    # AQ-5 A/R aging stacked bar
    f = go.Figure()
    for i, (ct, g) in enumerate(sorted(aq5.groupby("client_type"))):
        g = g.sort_values("aging_bucket")
        f.add_bar(x=g.aging_bucket.str[2:], y=g.open_balance, name=ct.title(), marker_color=S[i],
                  marker_line=dict(color="white", width=2))
    f.update_layout(barmode="stack", hovermode="closest")
    figs.append(("AQ-5", style(f, "Open receivables by days past due (USD, today)", "USD"),
                 "Invoice total minus all payments (client and insurer). Over 30 days past due blocks electives (BR-01)."))

    # AQ-8 tight turnaround %
    d8 = aq8[aq8.month.isin(month_list)]
    f = go.Figure()
    for i, (room, g) in enumerate(sorted(d8.groupby("room_number"))):
        f.add_scatter(x=g.month, y=g.tight_pct, name=room, mode="lines+markers",
                      line=dict(color=S[i], width=2), marker=dict(size=8))
    figs.append(("AQ-8", style(f, "Suite turnovers under 30 min (% of turnovers)", "%"),
                 "Below 30 min there is not enough time to clean and re-sterilise the suite (assumption)."))

    # AQ-6 table
    rows = "".join(
        f"<tr class='{'crit' if r.below_reorder_threshold else ''}'><td>{r.reorder_priority}</td>"
        f"<td>{html.escape(r.trade_name)}</td><td>{r.drug_schedule}</td><td>{r.units_on_hand:g}</td>"
        f"<td>{r.reorder_threshold:g}</td><td>{r.avg_daily_use:.2f}</td>"
        f"<td>{'' if pd.isna(r.days_of_cover) else f'{r.days_of_cover:.1f}'}</td>"
        f"<td>{'&#9888; Reorder' if r.below_reorder_threshold else 'OK'}</td></tr>"
        for r in aq6.itertuples())
    table = ("<table><thead><tr><th>#</th><th>Medication</th><th>Schedule</th><th>On hand</th><th>Reorder at</th>"
             "<th>Avg use/day (90 d)</th><th>Days of cover</th><th>Status</th></tr></thead>"
             f"<tbody>{rows}</tbody></table>")
    return tiles, figs, table


PAGE = """<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>ClinicOps Dashboard</title>
<script>{plotlyjs}</script>
<style>
:root{{--bg:#f6f7f9;--card:#fff;--text:#191919;--text2:#666;--line:#e3e5e8;--crit:#d03b3b}}
body{{margin:0;background:var(--bg);color:var(--text);font-family:Inter,"Segoe UI",Arial,sans-serif}}
header{{background:#1d3557;color:#fff;padding:18px 24px}}
header h1{{margin:0;font-size:22px}} header p{{margin:4px 0 0;color:#cfd8e3;font-size:13px}}
main{{padding:16px 24px;max-width:1400px;margin:auto}}
.filters{{display:flex;gap:12px;align-items:center;margin-bottom:14px;font-size:14px}}
.kpis{{display:grid;grid-template-columns:repeat(auto-fit,minmax(165px,1fr));gap:12px;margin-bottom:16px}}
.kpi{{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:12px 14px}}
.kpi .l{{font-size:12px;color:var(--text2)}} .kpi .v{{font-size:28px;font-weight:600;margin:4px 0}}
.kpi .s{{font-size:12px;color:var(--text2)}} .kpi.alert .v{{color:var(--crit)}}
.tag{{font-size:10px;color:var(--text2);border:1px solid var(--line);border-radius:4px;padding:0 4px;float:right}}
.grid{{display:grid;grid-template-columns:repeat(auto-fit,minmax(560px,1fr));gap:12px}}
.card{{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:6px 10px;min-width:0;overflow:hidden}}
.card .note{{font-size:12px;color:var(--text2);margin:0 6px 8px}}
table{{border-collapse:collapse;width:100%;font-size:13px}} th,td{{padding:6px 8px;border-bottom:1px solid var(--line);text-align:left}}
tr.crit td{{color:var(--crit);font-weight:600}}
footer{{font-size:12px;color:var(--text2);padding:16px 24px;max-width:1400px;margin:auto}}
@media (max-width:640px){{.grid{{grid-template-columns:1fr}} main{{padding:12px 16px}}}}
</style></head><body>
<header><h1>ClinicOps Operations Dashboard</h1>
<p>For the Practice Manager, Paws &amp; Palms Specialty Vet &amp; Surgical Hospital &middot;
Period: last {months} complete months (to {last_m}) &middot; Rooms: {room_type} &middot;
Refreshed {now} (DB time)</p></header>
<main>{filters}
<div class="kpis">{tiles}</div>
<div class="grid">{charts}
<div class="card"><h3 style="font-size:15px;margin:12px 6px">Medication stock cover and reorder priority
<span class="tag">AQ-6</span></h3>{table}<p class="note">Avg use from the last 90 days. Red = at or below reorder point.</p></div>
</div></main>
<footer>Data source: AWS RDS MySQL, database <b>clinicops_db</b>, read through views vw_aq1..vw_aq8
as <b>{user}</b> (read-only analyst role). All records are synthetic test data; patterns shown
are not facts about a real hospital.</footer>
<script>window.addEventListener('load',()=>document.querySelectorAll('.js-plotly-plot').forEach(d=>Plotly.Plots.resize(d)));</script>
</body></html>"""


def render(months=12, room_type="ALL", serve=False):
    data, user, db_now = load()
    tiles, figs, table = build(data, months, room_type)
    last_m = sorted(m for m in data["aq7"]["month"].unique() if m < datetime.now().strftime("%Y-%m"))[-1]
    tiles_html = "".join(
        f"<div class='kpi{' alert' if alert else ''}'><span class='tag'>{tag}</span><div class='l'>{html.escape(l)}</div>"
        f"<div class='v'>{v}</div><div class='s'>{html.escape(s)}</div></div>" for l, v, s, tag, alert in tiles)
    charts = "".join(
        f"<div class='card'><span class='tag' style='margin:8px'>{tag}</span>"
        f"{fig.to_html(full_html=False, include_plotlyjs=False, default_width='100%', config={'displaylogo': False, 'responsive': True})}"
        f"<p class='note'>{html.escape(note)}</p></div>" for tag, fig, note in figs)
    filters = ""
    if serve:
        opt = lambda val, cur: f"<option{' selected' if str(val) == str(cur) else ''}>{val}</option>"
        filters = ("<form class='filters'>Period (months): <select name='months' onchange='this.form.submit()'>"
                   + "".join(opt(m, months) for m in (3, 6, 12)) + "</select> Rooms: "
                   "<select name='room_type' onchange='this.form.submit()'>"
                   + "".join(opt(r, room_type) for r in ("ALL", "SURGERY_SUITE", "EXAM_ROOM")) + "</select></form>")
    # plotly.js is embedded so the exported file works offline (no CDN at the defense)
    return PAGE.format(plotlyjs=get_plotlyjs(), months=months, last_m=last_m, room_type=room_type, now=db_now, filters=filters,
                       tiles=tiles_html, charts=charts, table=table, user=html.escape(str(user)))


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        q = parse_qs(urlparse(self.path).query)
        if urlparse(self.path).path != "/":
            self.send_error(404); return
        try:
            months = int(q.get("months", ["12"])[0]); room = q.get("room_type", ["ALL"])[0]
            body = render(months if months in (3, 6, 12) else 12,
                          room if room in ("ALL", "SURGERY_SUITE", "EXAM_ROOM") else "ALL", serve=True).encode()
            self.send_response(200)
        except Exception as e:  # show DB errors instead of a blank page
            body = f"<pre>Dashboard error: {html.escape(str(e))}</pre>".encode(); self.send_response(500)
        self.send_header("Content-Type", "text/html; charset=utf-8"); self.end_headers(); self.wfile.write(body)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--serve", action="store_true")
    ap.add_argument("--port", type=int, default=8050)
    ap.add_argument("--months", type=int, default=12, choices=[3, 6, 12])
    ap.add_argument("--room-type", default="ALL", choices=["ALL", "SURGERY_SUITE", "EXAM_ROOM"])
    ap.add_argument("--out", default="dashboard.html")
    a = ap.parse_args()
    if a.serve:
        print(f"Serving on http://localhost:{a.port}  (Ctrl+C to stop)")
        HTTPServer(("127.0.0.1", a.port), Handler).serve_forever()
    else:
        with open(a.out, "w", encoding="utf-8") as fh:
            fh.write(render(a.months, a.room_type))
        print(f"Wrote {a.out}")
