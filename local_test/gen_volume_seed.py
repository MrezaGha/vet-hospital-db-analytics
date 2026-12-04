"""
Optional volume add-on for Person B's seed - written by Person C.

B's 02_seed_data.sql has 12 hand-made appointments with stable IDs for the
tests. That is right for T-xx cases but too thin for monthly trends and
window functions. This script writes 02b_seed_volume.sql: about 15 months
of extra history that REUSES B's rooms, staff, services and drugs and
starts every new ID at 1001, so B's rows and test IDs stay untouched.

Run order:  01_schema -> 02_seed_data -> 02b_seed_volume -> 03_procedures_triggers
(before 03, because the history inserts final statuses and its own audit rows,
 which the BR-04 trigger would otherwise block).

Edge cases: ~11 % elective cancellations (a third < 24 h, with $75
CANCELLATION_PENALTY invoices), emergency cases, invoices 30+/90+ days
overdue, controlled drugs dispensed but never billed (more before the
Sep 2026 go-live), insured pets with 70/80/90 % cover, fee snapshots
6 % below today's catalog before 2026-07-01 (BR-06).

Needs B's seed loaded locally (reads B's appointments to avoid overlaps).
Usage:  python gen_volume_seed.py  ->  ../sql/02b_seed_volume.sql
"""
import random
from datetime import datetime, date, timedelta
from pathlib import Path

import pymysql

random.seed(686)
TODAY = datetime(2026, 12, 4)               # fixed so the file is reproducible
START, END = date(2025, 9, 5), date(2027, 1, 31)
OUT = Path(__file__).resolve().parent.parent / "sql" / "02b_seed_volume.sql"
ID0 = 1000

db = pymysql.connect(unix_socket="/run/mysqld/mysqld.sock", user="root", database="clinicops_db")
cur = db.cursor()
cur.execute("SELECT veterinarian_id, room_id, scheduled_start, scheduled_end FROM appointment WHERE status<>'CANCELLED' AND appointment_id <= 1000")
B_APPTS = cur.fetchall()
cur.execute("SELECT service_id, service_name, standard_fee FROM service_catalog")
SVC = {r[0]: (r[1], float(r[2])) for r in cur.fetchall()}
cur.execute("SELECT medication_id, trade_name, current_unit_price, drug_schedule FROM medication_inventory")
MED = {r[0]: (r[1], float(r[2]), r[3]) for r in cur.fetchall()}
db.close()

VETS, ANESTH, TECHS, RECEPTION = [1, 2], 3, [4, 5], 6
SUITES, EXAM_ROOMS = [1, 2], [3, 4, 5, 6]
SURGERIES, EXAMS, ANES, EMERG, XRAY = [5, 6, 7], [1, 2, 3, 4], 9, 8, 4

rows = {t: [] for t in ["client", "individual_client", "commercial_rescue", "patient_pet", "appointment",
                        "appointment_status_audit", "procedure_log", "dispensed_medication", "invoice",
                        "invoice_line_item", "payment_transaction"]}
COLS = {
    "client": "client_id,client_type,primary_name,email,phone,address_line,city,state,postal_code,outstanding_balance,created_at",
    "individual_client": "client_id,drivers_license_no,emergency_contact_name,emergency_contact_phone",
    "commercial_rescue": "client_id,tax_exempt_id,organization_type,credit_limit,payment_terms_days",
    "patient_pet": "pet_id,client_id,name,species,breed,date_of_birth,gender,weight_kg,microchip_number,"
                   "has_insurance,insurance_provider,insurance_policy_no,insurance_coverage_pct,created_at",
    "appointment": "appointment_id,pet_id,veterinarian_id,room_id,planned_service_id,appointment_type,scheduled_start,"
                   "scheduled_end,actual_check_in,actual_discharge,status,cancellation_reason,created_at,updated_at",
    "appointment_status_audit": "appointment_id,previous_status,new_status,changed_by_user,changed_at,notes",
    "procedure_log": "procedure_log_id,appointment_id,service_id,performing_staff_id,performed_at,billed_fee_snapshot",
    "dispensed_medication": "dispense_id,procedure_log_id,medication_id,quantity_administered,billed_unit_price,"
                            "administered_at,administered_by_staff_id",
    "invoice": "invoice_id,invoice_number,appointment_id,invoice_type,client_id,issue_date,due_date,total_gross_amount,"
               "insurance_claim_amount,client_copay_amount,paid_amount,status,created_at",
    "invoice_line_item": "line_item_id,invoice_id,item_type,reference_id,item_description,quantity,unit_price_snapshot",
    "payment_transaction": "payment_id,invoice_id,payment_date,payment_method,amount_paid,gateway_reference_code,"
                           "processed_by_staff_id",
}

# ---------------- clients and pets ----------------
first = ["Emma", "Noah", "Olivia", "Lucas", "Mia", "Ethan", "Sofia", "Mateo", "Chloe", "Leo", "Zoe", "Jack"]
last = ["Nguyen", "Garcia", "Kim", "Patel", "Lopez", "Martin", "Rossi", "Silva", "Chen", "Diaz"]
N_CLIENTS = 180
TERMS, pet_owner, pet_cov = {}, {}, {}
pid = ID0
for i in range(1, N_CLIENTS + 1):
    cid = ID0 + i
    rescue = i % 15 == 0
    name = f"{random.choice(['Harbor', 'Sunset', 'Second Chance', 'Coastal'])} Rescue {i}" if rescue \
        else f"{random.choice(first)} {random.choice(last)}"
    created = datetime(2024, 1, 1) + timedelta(days=random.randint(0, 600))
    rows["client"].append((cid, "COMMERCIAL" if rescue else "INDIVIDUAL", name, f"vol.client{i}@example.test",
                           f"555-{7000 + i}", f"{100 + i} Harbor Dr",
                           random.choice(["San Diego", "La Jolla", "Chula Vista", "El Cajon"]), "CA",
                           f"92{i % 200:03d}", 0, created))
    if rescue:
        TERMS[cid] = 45
        rows["commercial_rescue"].append((cid, f"VOL-TAX-{i:05d}", "501(c)(3) Animal Rescue", 8000, 45))
    else:
        TERMS[cid] = 30
        rows["individual_client"].append((cid, f"VOL-DL-{i:06d}", "Emergency Contact", f"555-{8000 + i}"))
    for _ in range(6 if rescue else random.choice([1, 1, 1, 2, 3])):
        pid += 1
        sp = random.choice(["CANINE", "CANINE", "FELINE", "FELINE", "EXOTIC", "AVIAN"])
        cov = random.choice([0, 0, 0, 70, 80, 90])
        rows["patient_pet"].append((pid, cid, f"Pet{pid}", sp, "Mixed", date(2012, 1, 1) + timedelta(days=random.randint(0, 4500)),
                                    random.choice(["NEUTERED_MALE", "SPAYED_FEMALE", "INTACT_MALE", "INTACT_FEMALE"]),
                                    round(random.uniform(0.2, 1.5) if sp == "AVIAN" else random.uniform(3, 45), 2),
                                    f"VOL-MC-{pid:06d}", cov > 0, "HealthyPaws" if cov else None,
                                    f"VOL-POL-{pid:05d}" if cov else None, cov, created))
        pet_owner[pid], pet_cov[pid] = cid, cov / 100
PET_IDS = list(pet_owner)

# ---------------- appointments (no overlap with B's rows or each other) ----------------
busy_vet, busy_room = {}, {}
for v, r, s, e in B_APPTS:
    busy_vet.setdefault(v, []).append((s, e))
    busy_room.setdefault(r, []).append((s, e))


def free(lst, s, e):
    return all(e <= bs or s >= be for bs, be in lst)


def book(v, r, s, e):
    busy_vet.setdefault(v, []).append((s, e))
    busy_room.setdefault(r, []).append((s, e))


appts = []
d = START
while d <= END:
    day0 = datetime.combine(d, datetime.min.time())
    # surgery block: each suite, 0-3 cases
    for room in SUITES:
        t = day0 + timedelta(hours=8)
        for _ in range(random.randint(0, 1) if d.weekday() >= 5 else random.randint(1, 3)):
            svc = random.choice(SURGERIES)
            s = t
            e = s + timedelta(minutes=random.choice([90, 120, 120, 150, 180]))
            vets = [v for v in VETS if free(busy_vet.get(v, []), s, e)]
            if e.hour < 20 and vets and free(busy_room.get(room, []), s, e):
                v = random.choice(vets)
                book(v, room, s, e)
                appts.append(dict(room=room, vet=v, s=s, e=e, kind="SURG", svc=svc))
            t = e + timedelta(minutes=random.choice([15, 20, 30, 45, 60, 90, 120]))
    # exam rooms: fill vet time that is left, Mon-Sat
    if d.weekday() < 6:
        for room in EXAM_ROOMS:
            t = day0 + timedelta(hours=9)
            for _ in range(random.randint(1, 5)):
                s = t + timedelta(minutes=30 * random.randint(0, 3))
                e = s + timedelta(minutes=random.choice([30, 30, 45, 60]))
                if e.hour >= 18:
                    break
                vets = [v for v in VETS if free(busy_vet.get(v, []), s, e)]
                if vets and free(busy_room.get(room, []), s, e):
                    v = random.choice(vets)
                    book(v, room, s, e)
                    appts.append(dict(room=room, vet=v, s=s, e=e, kind="EXAM", svc=random.choice(EXAMS)))
                t = e
    # a few emergencies in the triage bay, evenings
    if random.random() < 0.25:
        s = day0 + timedelta(hours=random.choice([19, 20, 21]))
        e = s + timedelta(hours=1)
        vets = [v for v in VETS if free(busy_vet.get(v, []), s, e)]
        if vets and free(busy_room.get(8, []), s, e):
            v = random.choice(vets)
            book(v, 8, s, e)
            appts.append(dict(room=8, vet=v, s=s, e=e, kind="EMRG", svc=EMERG))
    d += timedelta(days=1)

appts.sort(key=lambda a: a["s"])
keep = []
for a in appts:
    a["pet"] = random.choice(PET_IDS)
    a["type"] = "EMERGENCY" if a["kind"] == "EMRG" or (a["kind"] == "SURG" and random.random() < 0.08) else "ELECTIVE"
    lead = timedelta(hours=random.randint(1, 10)) if a["type"] == "EMERGENCY" else \
        timedelta(days=random.choice([1, 2, 3, 5, 7, 10, 14, 21, 30, 45]), hours=random.randint(0, 10))
    a["booked"] = a["s"] - lead
    if a["booked"] > TODAY:
        continue                                   # not booked yet
    a["cancelled_at"] = None
    if a["e"] < TODAY:
        if a["type"] == "ELECTIVE" and random.random() < (0.16 if lead.days >= 14 else 0.08):
            a["status"] = "CANCELLED"
            hrs = random.randint(2, 20) if random.random() < 0.35 else random.randint(26, 24 * 6)
            a["cancelled_at"] = max(a["booked"] + timedelta(hours=1), a["s"] - timedelta(hours=hrs))
        elif a["kind"] == "SURG" and a["s"] > TODAY - timedelta(days=3):
            a["status"] = "RECOVERY"
        else:
            a["status"] = "COMPLETED"
    else:
        a["status"] = "CONFIRMED"
    keep.append(a)
appts = keep

aid = ID0
for a in appts:
    aid += 1
    a["id"] = aid
    done = a["status"] in ("COMPLETED", "RECOVERY")
    last_change = a["cancelled_at"] or (a["e"] + timedelta(hours=3) if a["status"] == "COMPLETED" else a["booked"])
    rows["appointment"].append((aid, a["pet"], a["vet"], a["room"], a["svc"], a["type"], a["s"], a["e"],
                                a["s"] - timedelta(minutes=15) if done else None,
                                a["e"] + timedelta(hours=3) if a["status"] == "COMPLETED" else None,
                                a["status"], "Owner request" if a["status"] == "CANCELLED" else None,
                                a["booked"], last_change))
    if a["status"] == "CANCELLED":
        path = [("CONFIRMED", a["booked"]), ("CANCELLED", a["cancelled_at"])]
    elif a["status"] == "CONFIRMED":
        path = [("CONFIRMED", a["booked"])]
    else:
        path = [("CONFIRMED", a["booked"]), ("CHECKED_IN", a["s"] - timedelta(minutes=15)), ("IN_SURGERY", a["s"]),
                ("RECOVERY", a["e"])] + ([("COMPLETED", a["e"] + timedelta(hours=3))] if a["status"] == "COMPLETED" else [])
    prev = None
    for st, ts in path:
        rows["appointment_status_audit"].append((aid, prev, st, "seed_volume@localhost", ts,
                                                 "Historical status (volume seed)."))
        prev = st

# ---------------- clinical records and billing ----------------
plid, did, iid, lid, payid = ID0, ID0, ID0, ID0, ID0
inv_of = {}


def fee_at(sid, when):        # catalog fees rose 6 % on 2026-07-01; snapshots keep the old price
    return round(SVC[sid][1] / 1.06, 2) if when < datetime(2026, 7, 1) else SVC[sid][1]


def price_at(mid, when):
    return round(MED[mid][1] / 1.06, 2) if when < datetime(2026, 7, 1) else MED[mid][1]


def add_invoice(a, itype, issue, total, ins):
    global iid
    iid += 1
    owner = pet_owner[a["pet"]]
    rows["invoice"].append([iid, f"VOL-INV-{iid:06d}", a["id"], itype, owner, issue,
                            issue + timedelta(days=TERMS[owner]), total, ins, round(total - ins, 2), 0, "UNPAID",
                            datetime.combine(issue, datetime.min.time()) + timedelta(hours=17)])
    return rows["invoice"][-1]


for a in appts:
    if a["status"] == "CANCELLED":
        if a["s"] - a["cancelled_at"] < timedelta(hours=24):                    # BR-08
            inv = add_invoice(a, "CANCELLATION_PENALTY", a["cancelled_at"].date(), 75.00, 0.00)
            lid += 1
            rows["invoice_line_item"].append((lid, inv[0], "CANCELLATION_PENALTY", None,
                                              "Late cancellation penalty", 1, 75.00))
            inv_of[a["id"]] = inv
        continue
    if a["status"] not in ("COMPLETED", "RECOVERY"):
        continue
    svcs = [(a["svc"], a["vet"])]
    if a["kind"] == "SURG":
        svcs.append((ANES, ANESTH))
        if random.random() < 0.35:
            svcs.append((XRAY, a["vet"]))
    lines = []
    for sid, staff in svcs:
        plid += 1
        fee = fee_at(sid, a["s"])
        rows["procedure_log"].append((plid, a["id"], sid, staff, a["s"] + timedelta(minutes=10), fee))
        lines.append(("PROCEDURE_FEE", plid, SVC[sid][0], 1, fee))
        if sid in SURGERIES or sid == EMERG:
            for m in random.sample(sorted(MED), random.randint(1, 3) if sid == EMERG else random.randint(2, 4)):
                did += 1
                q = random.choice([1, 1, 2]) if MED[m][0] not in ("Isoflurane", "Dextrose") else random.choice([4, 5, 6, 8])
                p = price_at(m, a["s"])
                rows["dispensed_medication"].append((did, plid, m, q, p, a["s"] + timedelta(minutes=15),
                                                     random.choice(TECHS)))
                miss = 0.14 if MED[m][2] != "NON_CONTROLLED" else 0.04          # paper-chart era leakage
                if a["s"] >= datetime(2026, 9, 1):
                    miss /= 5                                                  # after go-live (synthetic)
                if random.random() >= miss:
                    lines.append(("MEDICATION_CHARGE", did, MED[m][0], q, p))
    if a["status"] == "RECOVERY":
        continue                                                               # not discharged yet
    total = round(sum(q * p for *_, q, p in lines), 2)
    ins = round(total * pet_cov[a["pet"]], 2)
    inv = add_invoice(a, "TREATMENT", (a["e"] + timedelta(hours=3)).date(), total, ins)
    for t, ref, desc, q, p in lines:
        lid += 1
        rows["invoice_line_item"].append((lid, inv[0], t, ref, desc, q, p))
    inv_of[a["id"]] = inv

# ---------------- payments ----------------
balance = {}
for a in appts:
    inv = inv_of.get(a["id"])
    if not inv:
        continue
    total, ins, copay, issue = inv[7], inv[8], inv[9], inv[5]
    paid, pays = 0.0, []
    if ins > 0:
        dt = datetime.combine(issue, datetime.min.time()) + timedelta(days=random.randint(8, 45), hours=10)
        if dt < TODAY and random.random() < 0.99:
            pays.append(("INSURANCE_DIRECT_DEPOSIT", ins, dt))
            paid += ins
    dt = datetime.combine(issue, datetime.min.time()) + timedelta(days=random.choice([0, 0, 0, 2, 10, 25, 40, 70]), hours=11)
    r = random.random()
    if dt < TODAY and r < 0.988:
        pays.append((random.choice(["CREDIT_CARD", "CREDIT_CARD", "DEBIT_CARD", "CASH", "CARE_CREDIT"]), copay, dt))
        paid += copay
    elif dt < TODAY and r < 0.995 and copay > 50:
        pays.append(("CREDIT_CARD", round(copay / 2, 2), dt))
        paid += round(copay / 2, 2)
    for method, amt, when in pays:
        payid += 1
        rows["payment_transaction"].append((payid, inv[0], when, method, amt, f"VOL-PAY-{payid:06d}", RECEPTION))
    paid = round(paid, 2)
    days_over = (TODAY.date() - inv[6]).days
    inv[10] = paid
    inv[11] = "PAID" if abs(paid - total) < 0.01 else (
        "SENT_TO_COLLECTIONS" if paid == 0 and days_over > 90 else ("PARTIALLY_PAID" if paid > 0 else "UNPAID"))
    balance[inv[4]] = balance.get(inv[4], 0) + max(total - paid, 0)

for c in rows["client"]:
    if c[0] in balance:
        rows["client"][rows["client"].index(c)] = c[:9] + (round(balance[c[0]], 2),) + c[10:]


# ---------------- write SQL ----------------
def lit(v):
    if v is None:
        return "NULL"
    if isinstance(v, bool):
        return "TRUE" if v else "FALSE"
    if isinstance(v, (int, float)):
        return repr(round(v, 2)) if isinstance(v, float) else str(v)
    if isinstance(v, datetime):
        return f"'{v:%Y-%m-%d %H:%M:%S}'"
    if isinstance(v, date):
        return f"'{v:%Y-%m-%d}'"
    return "'" + str(v).replace("'", "''") + "'"


with OUT.open("w") as f:
    f.write(f"""-- ============================================================================
-- 02b_seed_volume.sql  |  optional volume add-on to Person B's 02_seed_data.sql
-- Generated by local_test/gen_volume_seed.py (Person C), fixed date {TODAY:%Y-%m-%d}.
-- Run AFTER 02_seed_data.sql and BEFORE 03_procedures_triggers.sql.
-- Reuses B's rooms, staff, services and drugs. All new IDs start at {ID0 + 1},
-- so B's rows and the test IDs that point at them are unchanged.
-- Adds {len(rows['appointment'])} appointments ({START:%b %Y} - {END:%b %Y}) so monthly
-- trends and window functions in 05_analytics_and_index.sql have data.
-- ============================================================================
USE clinicops_db;
START TRANSACTION;
""")
    for t, data in rows.items():
        f.write(f"\n-- {t}: {len(data)} rows\n")
        for i in range(0, len(data), 400):
            f.write(f"INSERT INTO {t} ({COLS[t]}) VALUES\n")
            f.write(",\n".join("(" + ",".join(lit(v) for v in r) + ")" for r in data[i:i + 400]) + ";\n")
    f.write("\nCOMMIT;\nSELECT '02b_seed_volume.sql loaded' AS status,\n")
    f.write("       (SELECT COUNT(*) FROM appointment) AS appointments, (SELECT COUNT(*) FROM invoice) AS invoices;\n")
print(OUT, {t: len(v) for t, v in rows.items()})
