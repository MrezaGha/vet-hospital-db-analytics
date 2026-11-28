"""
Local test fixture generator (Person C).

NOT the official seed data - Person B owns that. This only fills the
provisional schema so the analytics views, index benchmark and tests
can be executed and checked by hand before B's generator is ready.

Covers Sep 2025 - Feb 2027 (past = Sep 2025..Nov 27 2026, future bookings after).
Edge cases built in: cancellations (some <24h), unbilled controlled
substances, overdue invoices, medications below reorder point.

Usage:  python gen_test_data.py            (connects as root via local socket)
"""
import random
from datetime import datetime, date, timedelta

import pymysql

random.seed(686)
TODAY = datetime(2026, 11, 28)
START = date(2025, 9, 1)
END = date(2027, 1, 31)

conn = pymysql.connect(unix_socket="/run/mysqld/mysqld.sock", user="root",
                       database="clinicops", autocommit=False)
cur = conn.cursor()

# ---------------- master data ----------------
rooms = [("SUITE-1", "SURGERY", "Ortho table, C-arm"), ("SUITE-2", "SURGERY", "Soft-tissue, laparoscopy")]
rooms += [(f"EXAM-{i}", "EXAM", "Standard exam") for i in range(1, 7)]
rooms += [("REC-1", "RECOVERY", "ICU cages, O2")]
cur.executemany("INSERT INTO facility_room(room_code,room_type,equipment) VALUES (%s,%s,%s)", rooms)

staff = [("Dr. Ava Bennett", "SURGEON", 145), ("Dr. Liam Vance", "SURGEON", 150),
         ("Dr. Priya Shah", "SURGEON", 140), ("Dr. Marco Ruiz", "SURGEON", 135),
         ("Dr. Hannah Cole", "ANESTHETIST", 120), ("Dr. Omar Haddad", "ANESTHETIST", 118),
         ("Jess Moreno", "TECH", 32), ("Tyler Brooks", "TECH", 30),
         ("Nina Park", "TECH", 31), ("Sam Okafor", "TECH", 29),
         ("Rita Gomez", "RECEPTION", 22), ("Paul Weber", "MANAGER", 48)]
cur.executemany("INSERT INTO staff_member(full_name,staff_role,hourly_rate) VALUES (%s,%s,%s)", staff)
SURGEONS = [1, 2, 3, 4]
TECHS = [7, 8, 9, 10]

services = [("EXM-CON", "Specialist consultation", 75, 0), ("EXM-REC", "Post-op recheck", 55, 0),
            ("DIA-XR", "Digital radiographs", 180, 0), ("DIA-US", "Abdominal ultrasound", 320, 0),
            ("SUR-TPLO", "TPLO cruciate repair", 2400, 1), ("SUR-FBR", "Foreign body removal", 1850, 1),
            ("SUR-MAS", "Mass excision", 980, 1), ("SUR-SPY", "Ovariohysterectomy (complex)", 650, 1),
            ("SUR-FHO", "Femoral head ostectomy", 1600, 1), ("ANE-GEN", "General anesthesia (per case)", 420, 1)]
cur.executemany("INSERT INTO service_catalog VALUES (%s,%s,%s,%s)", services)
FEE = {s[0]: s[2] for s in services}
SURGERIES = ["SUR-TPLO", "SUR-FBR", "SUR-MAS", "SUR-SPY", "SUR-FHO"]
EXAMS = ["EXM-CON", "EXM-REC", "DIA-XR", "DIA-US"]

meds = [("DIN-1001", "Propofol 10mg/mL vial", "Anesthetic", "NONE", 38, 40, 28.50),
        ("DIN-1002", "Isoflurane 250mL", "Anesthetic", "NONE", 22, 10, 96.00),
        ("DIN-1003", "Ketamine 100mg/mL", "Anesthetic", "III", 14, 12, 41.00),
        ("DIN-1004", "Hydromorphone 2mg/mL", "Opioid", "II", 9, 15, 33.00),
        ("DIN-1005", "Fentanyl 50mcg/mL", "Opioid", "II", 25, 15, 27.00),
        ("DIN-1006", "Buprenorphine 0.3mg/mL", "Opioid", "III", 60, 20, 18.00),
        ("DIN-1007", "Meloxicam 5mg/mL", "NSAID", "NONE", 120, 30, 9.50),
        ("DIN-1008", "Cefazolin 1g vial", "Antibiotic", "NONE", 75, 25, 14.00),
        ("DIN-1009", "Dexmedetomidine 0.5mg/mL", "Sedative", "NONE", 18, 20, 52.00),
        ("DIN-1010", "Midazolam 5mg/mL", "Sedative", "IV", 31, 12, 12.00)]
cur.executemany("""INSERT INTO medication_inventory(din,trade_name,category,dea_schedule,units_on_hand,
                   reorder_point,unit_price) VALUES (%s,%s,%s,%s,%s,%s,%s)""", meds)
MED_PRICE = {i + 1: m[6] for i, m in enumerate(meds)}
MED_SCHED = {i + 1: m[3] for i, m in enumerate(meds)}
SURG_MEDS = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]

# clients + pets
first = ["Emma", "Noah", "Olivia", "Lucas", "Mia", "Ethan", "Sofia", "Mateo", "Chloe", "Leo", "Zoe", "Jack"]
last = ["Nguyen", "Garcia", "Kim", "Patel", "Lopez", "Martin", "Rossi", "Silva", "Chen", "Diaz"]
clients = []
for i in range(1, 341):
    rescue = i % 17 == 0
    name = f"{random.choice(['Harbor', 'Sunset', 'Second Chance', 'Coastal'])} Rescue {i}" if rescue \
        else f"{random.choice(first)} {random.choice(last)}"
    created = datetime(2024, 1, 1) + timedelta(days=random.randint(0, 600))
    clients.append((f"AC{i:06d}", "RESCUE" if rescue else "INDIVIDUAL", name,
                    f"client{i}@example.test", f"619-555-{i:04d}", created))
cur.executemany("""INSERT INTO client(account_no,client_type,display_name,email,phone,created_at)
                   VALUES (%s,%s,%s,%s,%s,%s)""", clients)
for cid in range(1, 341):
    if cid % 17 == 0:
        cur.execute("INSERT INTO commercial_rescue VALUES (%s,%s,%s)", (cid, f"95-{cid:07d}", 45))
    else:
        cur.execute("INSERT INTO individual_client VALUES (%s,%s,%s)",
                    (cid, f"D{cid:07d}", date(1960, 1, 1) + timedelta(days=random.randint(0, 15000))))
INSURED = {cid for cid in range(1, 341) if random.random() < 0.4}
pets = []
species = [("Dog", ["Labrador", "German Shepherd", "Mixed", "Golden Retriever", "Bulldog"]),
           ("Cat", ["Domestic Shorthair", "Maine Coon", "Siamese"])]
pet_owner = {}
pid = 0
for cid in range(1, 341):
    for _ in range(random.choice([1, 1, 1, 2, 3]) if cid % 17 else 6):
        pid += 1
        sp, breeds = random.choice(species)
        pets.append((cid, f"985{pid:09d}", f"Pet{pid}", sp, random.choice(breeds),
                     date(2012, 1, 1) + timedelta(days=random.randint(0, 4500)), None,
                     f"POL-{pid:06d}" if cid in INSURED else None))
        pet_owner[pid] = cid
cur.executemany("""INSERT INTO patient_pet(client_id,microchip_no,pet_name,species,breed,birth_date,medical_alert,
                   insurance_policy_no) VALUES (%s,%s,%s,%s,%s,%s,%s,%s)""", pets)
PET_IDS = list(pet_owner)

# ---------------- appointments ----------------
vet_busy = {}  # (vet, date) -> list of (start,end)


def vet_free(v, s, e):
    return all(e <= bs or s >= be for bs, be in vet_busy.get((v, s.date()), []))


appts = []  # dicts
d = START
while d <= END:
    # surgeries: two suites, 2-4 cases each per day (fewer on weekends)
    n_cases = random.randint(1, 2) if d.weekday() >= 5 else random.randint(2, 4)
    for room_id in (1, 2):
        t = datetime.combine(d, datetime.min.time()) + timedelta(hours=8)
        for _ in range(n_cases):
            dur = random.choice([60, 90, 120, 150, 180])
            s, e = t, t + timedelta(minutes=dur)
            if e.hour >= 20:
                break
            vets = [v for v in SURGEONS if vet_free(v, s, e)]
            if vets:
                v = random.choice(vets)
                vet_busy.setdefault((v, d), []).append((s, e))
                appts.append(dict(room=room_id, vet=v, s=s, e=e, kind="SURG"))
            t = e + timedelta(minutes=random.choice([20, 30, 30, 45, 60, 90]))
    # exam consults: rooms 3..8
    if d.weekday() < 6:
        for room_id in range(3, 9):
            t = datetime.combine(d, datetime.min.time()) + timedelta(hours=9)
            for _ in range(random.randint(2, 6)):
                s = t + timedelta(minutes=30 * random.randint(0, 2))
                e = s + timedelta(minutes=30)
                if e.hour >= 18:
                    break
                vets = [v for v in SURGEONS if vet_free(v, s, e)]
                if vets:
                    v = random.choice(vets)
                    vet_busy.setdefault((v, d), []).append((s, e))
                    appts.append(dict(room=room_id, vet=v, s=s, e=e, kind="EXAM"))
                t = e
    d += timedelta(days=1)

appts.sort(key=lambda a: a["s"])
appt_rows = []
for a in appts:
    a["pet"] = random.choice(PET_IDS)
    lead = timedelta(days=random.choice([1, 2, 3, 5, 7, 10, 14, 21, 30]), hours=random.randint(0, 10))
    a["booked"] = a["s"] - lead
    a["elective"] = 0 if (a["kind"] == "SURG" and random.random() < 0.15) else 1
    if a["booked"] > TODAY:
        a["skip"] = True
        continue
    a["skip"] = False
    if a["e"] < TODAY - timedelta(days=1):
        if random.random() < 0.11:
            a["status"] = "CANCELLED"
            late = random.random() < 0.35
            hrs = random.randint(1, 20) if late else random.randint(26, 24 * 6)
            a["cancelled_at"] = max(a["booked"] + timedelta(hours=1), a["s"] - timedelta(hours=hrs))
        else:
            a["status"] = "COMPLETED"
            a["cancelled_at"] = None
    elif a["s"] < TODAY:
        a["status"] = random.choice(["RECOVERY", "COMPLETED"]) if a["kind"] == "SURG" else "COMPLETED"
        a["cancelled_at"] = None
    else:
        a["status"] = "CONFIRMED"
        a["cancelled_at"] = None
appts = [a for a in appts if not a["skip"]]

for a in appts:
    cur.execute("""INSERT INTO appointment(patient_id,vet_id,room_id,scheduled_start,scheduled_end,
                   is_elective,status,booked_at,cancelled_at) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
                (a["pet"], a["vet"], a["room"], a["s"], a["e"], a["elective"], a["status"],
                 a["booked"], a["cancelled_at"]))
    a["id"] = cur.lastrowid
    hist = {"CONFIRMED": ["CONFIRMED"], "CANCELLED": ["CONFIRMED", "CANCELLED"],
            "RECOVERY": ["CONFIRMED", "CHECKED_IN", "IN_SURGERY", "RECOVERY"],
            "COMPLETED": ["CONFIRMED", "CHECKED_IN", "IN_SURGERY", "RECOVERY", "COMPLETED"]}[a["status"]]
    if a["kind"] == "EXAM" and a["status"] == "COMPLETED":
        hist = ["CONFIRMED", "CHECKED_IN", "COMPLETED"]
    prev = None
    for i, st in enumerate(hist):
        ts = a["booked"] if i == 0 else (a["cancelled_at"] if st == "CANCELLED"
                                         else a["s"] + (a["e"] - a["s"]) * (i - 1) / max(1, len(hist) - 2))
        appt_rows.append((a["id"], prev, st, ts, "system"))
        prev = st
cur.executemany("""INSERT INTO appointment_status_audit(appointment_id,old_status,new_status,changed_at,changed_by)
                   VALUES (%s,%s,%s,%s,%s)""", appt_rows)

# ---------------- clinical + billing ----------------
pay_rows = []
for a in appts:
    owner = pet_owner[a["pet"]]
    if a["status"] == "CANCELLED":
        if (a["s"] - a["cancelled_at"]) < timedelta(hours=24):
            issue = a["cancelled_at"].date()
            cur.execute("""INSERT INTO invoice(appointment_id,client_id,invoice_type,issue_date,due_date,
                           total_amount,insurance_portion,client_portion,payment_status)
                           VALUES (%s,%s,'CANCELLATION_FEE',%s,%s,75,0,75,'OPEN')""",
                        (a["id"], owner, issue, issue + timedelta(days=30)))
            inv = cur.lastrowid
            cur.execute("""INSERT INTO invoice_line(invoice_id,line_type,description,quantity,rate_snapshot,line_total)
                           VALUES (%s,'PENALTY','Late cancellation (<24h) BR-08',1,75,75)""", (inv,))
            a["inv"], a["inv_total"], a["inv_client"], a["inv_ins"] = inv, 75.0, 75.0, 0.0
        continue
    if a["status"] not in ("COMPLETED", "RECOVERY"):
        continue
    codes = [random.choice(SURGERIES), "ANE-GEN"] if a["kind"] == "SURG" else \
        random.sample(EXAMS, random.choice([1, 1, 2]))
    if a["kind"] == "SURG" and random.random() < 0.4:
        codes.append("DIA-XR")
    lines = []
    for c in codes:
        # fee snapshot: prices went up 6% on 2026-07-01 (tests BR-06 history)
        fee = round(FEE[c] * (1.06 if a["s"] >= datetime(2026, 7, 1) else 1.0), 2)
        cur.execute("""INSERT INTO procedure_log(appointment_id,service_code,tech_id,fee_snapshot,performed_at)
                       VALUES (%s,%s,%s,%s,%s)""", (a["id"], c, random.choice(TECHS), fee, a["s"]))
        pl = cur.lastrowid
        lines.append(("SERVICE", pl, None, c, 1, fee))
        if c in SURGERIES:
            for m in random.sample(SURG_MEDS, random.randint(2, 4)):
                q = random.choice([1, 1, 2, 3])
                cur.execute("""INSERT INTO dispensed_medication(procedure_log_id,medication_id,dosage,quantity,
                               unit_price_snapshot,dispensed_at) VALUES (%s,%s,%s,%s,%s,%s)""",
                            (pl, m, "per protocol", q, MED_PRICE[m], a["s"] + timedelta(minutes=15)))
                dm = cur.lastrowid
                # leakage: paper-chart era misses ~3% of lines, Schedule II misses ~12% before go-live
                miss = 0.12 if MED_SCHED[m] == "II" else 0.03
                if a["s"] >= datetime(2026, 9, 1):
                    miss /= 4  # after the new system went live (synthetic assumption)
                if random.random() >= miss:
                    lines.append(("MEDICATION", None, dm, f"MED {m}", q, MED_PRICE[m]))
    if a["status"] == "RECOVERY":
        continue  # not yet discharged / invoiced
    total = round(sum(q * r for *_, q, r in lines), 2)
    ins = round(total * 0.8, 2) if owner in INSURED else 0.0
    issue = a["e"].date()
    terms = 45 if owner % 17 == 0 else 30
    cur.execute("""INSERT INTO invoice(appointment_id,client_id,invoice_type,issue_date,due_date,
                   total_amount,insurance_portion,client_portion,payment_status)
                   VALUES (%s,%s,'DISCHARGE',%s,%s,%s,%s,%s,'OPEN')""",
                (a["id"], owner, issue, issue + timedelta(days=terms), total, ins, round(total - ins, 2)))
    inv = cur.lastrowid
    cur.executemany("""INSERT INTO invoice_line(invoice_id,line_type,procedure_log_id,dispensed_id,description,
                       quantity,rate_snapshot,line_total) VALUES (%s,%s,%s,%s,%s,%s,%s,%s)""",
                    [(inv, lt, pl, dm, desc, q, r, round(q * r, 2)) for lt, pl, dm, desc, q, r in lines])
    a["inv"], a["inv_total"], a["inv_client"], a["inv_ins"] = inv, total, total - ins, ins

# payments
for a in appts:
    if "inv" not in a:
        continue
    cur.execute("SELECT issue_date FROM invoice WHERE invoice_id=%s", (a["inv"],))
    issue = cur.fetchone()[0]
    paid = 0.0
    if a["inv_ins"] > 0:
        dt = datetime.combine(issue, datetime.min.time()) + timedelta(days=random.randint(10, 50), hours=10)
        if dt < TODAY and random.random() < 0.93:
            pay_rows.append((a["inv"], "INSURER", "INSURANCE_EFT", a["inv_ins"], dt, f"EFT{a['inv']}"))
            paid += a["inv_ins"]
    r = random.random()
    dt = datetime.combine(issue, datetime.min.time()) + timedelta(days=random.choice([0, 0, 0, 3, 12, 25, 40, 75]),
                                                                  hours=11)
    if dt < TODAY and r < 0.965:
        pay_rows.append((a["inv"], "CLIENT", random.choice(["CARD", "CARD", "CASH", "ACH"]),
                         round(a["inv_client"], 2), dt, f"tok_{a['inv']:07d}"))
        paid += a["inv_client"]
    elif dt < TODAY and r < 0.985 and a["inv_client"] > 50:
        part = round(a["inv_client"] * 0.5, 2)
        pay_rows.append((a["inv"], "CLIENT", "CARD", part, dt, f"tok_{a['inv']:07d}"))
        paid += part
    status = "PAID" if abs(paid - a["inv_total"]) < 0.01 else ("PARTIAL" if paid > 0 else "OPEN")
    cur.execute("UPDATE invoice SET payment_status=%s WHERE invoice_id=%s", (status, a["inv"]))
cur.executemany("""INSERT INTO payment_transaction(invoice_id,payer,method,amount,paid_at,auth_token)
                   VALUES (%s,%s,%s,%s,%s,%s)""", pay_rows)
# catalog shows today's prices (6% rise on 2026-07-01); old snapshots keep old prices
cur.execute("UPDATE service_catalog SET standard_fee = ROUND(standard_fee * 1.06, 2)")
conn.commit()
for t in ["client", "patient_pet", "appointment", "procedure_log", "dispensed_medication", "invoice",
          "invoice_line", "payment_transaction", "appointment_status_audit"]:
    cur.execute(f"SELECT COUNT(*) FROM {t}")
    print(f"{t:28s}{cur.fetchone()[0]:>8}")
conn.close()
