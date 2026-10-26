#!/usr/bin/env python3
"""
Liest die Finanzen-Excel (ein Blatt pro Monat + Sparkonto + Personen-Blätter)
und erzeugt daraus direkt die Datenbank-Datei der App (SQLite).

Aufruf:
  python3 tools/import_excel.py ~/Dokumente/Finanzen_<Name>_<Jahr>.xlsx --out "~/Google Drive/Finanzen/Finanzen.db"

Existiert die Datei schon, werden nur die enthaltenen Monate ersetzt; andere Monate,
Sparkonto-Buchungen und Personen bleiben erhalten (gleichnamige Personen werden ersetzt).
"""
import argparse, calendar, datetime as dt, re, sqlite3, sys, uuid
from pathlib import Path
import openpyxl

SCHEMA = """
create table if not exists meta (key text primary key, value text);
create table if not exists months (
  id text primary key, year integer not null, month integer not null,
  net_income real not null default 0, updated_at text, period_from text, period_to text, unique(year, month));
create table if not exists entries (
  id text primary key, month_id text not null references months(id) on delete cascade,
  section text not null, name text not null, amount real not null default 0,
  paid integer not null default 0, due_date text, sort_order integer not null default 0, created_at text,
  template_id text, deferred integer not null default 0, origin_id text, origin_label text);
create index if not exists entries_month_idx on entries(month_id, section, sort_order);
create table if not exists budgets (
  id text primary key, month_id text not null references months(id) on delete cascade,
  name text not null, date_from text, date_to text, budget real not null default 0,
  spent real not null default 0, sort_order integer not null default 0, template_id text);
create table if not exists cigarette_savings (
  id text primary key, month_id text not null references months(id) on delete cascade,
  entry_date text not null, amount real not null default 0);
create table if not exists savings_account (
  id text primary key, entry_date text not null, label text not null,
  amount real not null default 0, sort_order integer not null default 0);
create table if not exists persons (id text primary key, name text not null, created_at text);
create table if not exists loans (
  id text primary key, person_id text not null references persons(id) on delete cascade,
  entry_date text not null, description text not null default '', amount real not null default 0, created_at text);
create index if not exists loans_person_idx on loans(person_id, entry_date);
create table if not exists settings (key text primary key, value text);
create table if not exists recurring (
  id text primary key, section text not null, name text not null, amount real not null default 0,
  due_day integer, active integer not null default 1, sort_order integer not null default 0, end_date text);
insert or ignore into meta(key, value) values ('schema_version', '2');
"""

MONTHS = {'januar':1,'februar':2,'märz':3,'maerz':3,'april':4,'mai':5,'juni':6,'juli':7,
          'august':8,'september':9,'oktober':10,'november':11,'dezember':12}
SPECIAL_SHEETS = {'sparkonto'}

def q(s):
    return "'" + str(s).replace("'", "''") + "'"

def num(v):
    """Zahl aus Zelle; einfache Formeln wie =77+82.96 werden ausgewertet."""
    if v is None or v == '':
        return None
    if isinstance(v, (int, float)):
        return float(v)
    s = str(v).strip()
    if s.startswith('='):
        expr = s[1:]
        if re.fullmatch(r'[0-9.+\-*/() ]+', expr):
            return float(eval(expr, {'__builtins__': {}}, {}))
        return None
    try:
        return float(s.replace(',', '.'))
    except ValueError:
        return None

def date(v):
    if isinstance(v, dt.datetime): return v.date()
    if isinstance(v, dt.date): return v
    return None

def sqldate(d):
    return 'null' if d is None else q(d.isoformat())

def cell(ws_v, ws_f, coord):
    """Wert bevorzugt aus dem cached-Value-Workbook, sonst Formel auswerten."""
    v = ws_v[coord].value
    if v is None:
        v = ws_f[coord].value
    return v

def read_month_sheet(ws_v, ws_f):
    data = {'net_income': num(cell(ws_v, ws_f, 'B1')) or 0.0,
            'fixed': [], 'credit': [], 'other': [], 'budgets': [], 'cig': []}
    maxr = max(ws_v.max_row, ws_f.max_row)
    # Fixkosten D/E/F ab Zeile 3
    for r in range(3, maxr + 1):
        name = cell(ws_v, ws_f, f'D{r}')
        if name is None or str(name).strip() == '': continue
        amt = num(cell(ws_v, ws_f, f'E{r}')) or 0.0
        open_ = num(cell(ws_v, ws_f, f'F{r}')) or 0.0
        if amt == 0.0 and open_ != 0.0: amt = open_   # ältere Blätter: Betrag steht nur in "noch offen"
        data['fixed'].append(dict(name=str(name).strip(), amount=amt, paid=(open_ == 0.0), due=None))
    # Kredite H/I/J/K ab Zeile 3
    for r in range(3, maxr + 1):
        name = cell(ws_v, ws_f, f'H{r}')
        amt = num(cell(ws_v, ws_f, f'I{r}'))
        if (name is None or str(name).strip() == '') and amt is None: continue
        if amt is None: amt = 0.0
        open_ = num(cell(ws_v, ws_f, f'J{r}')) or 0.0
        if amt == 0.0 and open_ != 0.0: amt = open_
        if amt == 0.0 and open_ == 0.0 and (name is None or str(name).strip() == ''): continue
        data['credit'].append(dict(name=(str(name).strip() if name else ''), amount=amt,
                                   paid=(open_ == 0.0), due=date(cell(ws_v, ws_f, f'K{r}'))))
    # Kredite: leere Namen = Folgerate des vorherigen Namens
    last = ''
    for e in data['credit']:
        if e['name']: last = e['name']
        else: e['name'] = last or 'Rate'
    # Sonstige M/N ab Zeile 2
    for r in range(2, maxr + 1):
        name = cell(ws_v, ws_f, f'M{r}')
        amt = num(cell(ws_v, ws_f, f'N{r}'))
        if name is None and amt is None: continue
        data['other'].append(dict(name=str(name or '').strip(), amount=amt or 0.0, paid=True, due=None))
    # Budget-Block, zwei Layouts:
    #  neu (ab Okt): P Name | Q von | R bis | S Budget | T übertragen
    #  alt (Jan-Sep): P Name | Q1 Gesamt | R Budget | S übertragen  (keine Daten)
    header_q = cell(ws_v, ws_f, 'Q1')
    new_layout = isinstance(header_q, str) and header_q.strip().lower() == 'von'
    head_name = str(cell(ws_v, ws_f, 'P1') or '').strip().lower()
    n_week = 0
    for r in range(2, maxr + 1):
        name = cell(ws_v, ws_f, f'P{r}')
        name = str(name).strip() if name is not None else ''
        if new_layout:
            if not name: continue
            d_from, d_to = date(cell(ws_v, ws_f, f'Q{r}')), date(cell(ws_v, ws_f, f'R{r}'))
            budget, spent = num(cell(ws_v, ws_f, f'S{r}')), num(cell(ws_v, ws_f, f'T{r}')) or 0.0
        else:
            budget, spent = num(cell(ws_v, ws_f, f'R{r}')), num(cell(ws_v, ws_f, f'S{r}')) or 0.0
            d_from = d_to = None
            if budget is None: continue
            if not name or name.lower() == head_name:
                n_week += 1
                name = f'Woche {n_week}'
        data['budgets'].append(dict(name=name, d_from=d_from, d_to=d_to, budget=budget or 0.0, spent=spent))
    # Sparen (in der Excel "Zigaretten-Sparen") V/W ab Zeile 5
    for r in range(5, maxr + 1):
        d = date(cell(ws_v, ws_f, f'V{r}'))
        amt = num(cell(ws_v, ws_f, f'W{r}'))
        if d is None and amt is None: continue
        data['cig'].append(dict(date=d, amount=amt or 0.0))
    return data

def read_sparkonto(ws_v, ws_f, year):
    rows = []
    for r in range(2, ws_v.max_row + 1):
        label = cell(ws_v, ws_f, f'A{r}')
        amt = num(cell(ws_v, ws_f, f'B{r}'))
        if label is None or amt is None: continue
        m = MONTHS.get(str(label).strip().lower())
        d = dt.date(year, m, 1) if m else dt.date(year, 1, 1)
        rows.append(dict(date=d, label=str(label).strip(), amount=amt))
    return rows

def read_person(ws_v, ws_f):
    name = str(cell(ws_v, ws_f, 'A1') or ws_v.title).strip()
    loans, last_date = [], None
    for r in range(3, ws_v.max_row + 1):
        d = date(cell(ws_v, ws_f, f'A{r}'))
        desc = cell(ws_v, ws_f, f'B{r}')
        amt = num(cell(ws_v, ws_f, f'C{r}'))
        if amt is None and desc is None: continue
        if d: last_date = d
        loans.append(dict(date=d or last_date or dt.date.today(), desc=str(desc or '').strip(), amount=amt or 0.0))
    return name, loans

def iso_weeks(year, month, default_amount):
    """Mo–So-Wochen, die den Monat berühren (wie in der Excel)."""
    first = dt.date(year, month, 1)
    last = dt.date(year, month, calendar.monthrange(year, month)[1])
    monday = first - dt.timedelta(days=first.weekday())
    out, n = [], 1
    while monday <= last:
        out.append(dict(name=f'Woche {n}', d_from=monday, d_to=monday + dt.timedelta(days=6),
                        budget=default_amount, spent=0.0))
        monday += dt.timedelta(days=7); n += 1
    return out

def shift_month(d, year, month):
    if d is None: return None
    day = min(d.day, calendar.monthrange(year, month)[1])
    return dt.date(year, month, day)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('xlsx')
    ap.add_argument('--year', type=int, default=None)
    ap.add_argument('--out', default='Finanzen.db', help='Ziel-Datenbankdatei (z.B. "~/Google Drive/Finanzen/Finanzen.db")')
    ap.add_argument('--fill-missing', action='store_true', default=False,
                    help='Fehlende Monate aus dem Vormonat anlegen (normalerweise unnötig: die App legt Monate aus den Vorlagen an)')
    ap.add_argument('--start-day', type=int, default=28, help='Zahltag = Monatsbeginn (Standard 28, 1 = Kalendermonat)')
    ap.add_argument('--no-templates', action='store_true', help='Keine Vorlagen/Einstellungen aus dem letzten Monat ableiten')
    a = ap.parse_args()
    year = a.year or int((re.search(r'(20\d{2})', Path(a.xlsx).name) or [None, dt.date.today().year])[1])

    wb_f = openpyxl.load_workbook(a.xlsx, data_only=False)
    wb_v = openpyxl.load_workbook(a.xlsx, data_only=True)

    months, persons, savings = {}, [], []
    for ws_f in wb_f.worksheets:
        ws_v = wb_v[ws_f.title]
        key = ws_f.title.strip().lower()
        if key in MONTHS:
            months[MONTHS[key]] = read_month_sheet(ws_v, ws_f)
        elif key in SPECIAL_SHEETS:
            savings = read_sparkonto(ws_v, ws_f, year)
        else:
            name, loans = read_person(ws_v, ws_f)
            if loans: persons.append((name, loans))

    filled = []
    if a.fill_missing and months:
        for m in range(1, 13):
            if m in months: continue
            prev = max((k for k in months if k < m), default=None)
            if prev is None: continue
            p = months[prev]
            wk = next((b['budget'] for b in p['budgets'] if b['name'].lower().startswith('woche')), 50.0)
            months[m] = {'net_income': p['net_income'],
                         'fixed': [dict(e, paid=False) for e in p['fixed']],
                         'credit': [dict(e, paid=False, due=shift_month(e['due'], year, m)) for e in p['credit']],
                         'other': [], 'budgets': iso_weeks(year, m, wk), 'cig': []}
            filled.append(m)

    out_path = Path(a.out).expanduser()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(str(out_path))
    con.execute('pragma foreign_keys = on')
    con.executescript(SCHEMA)
    now = dt.datetime.now().isoformat(timespec='seconds')
    uid = lambda: str(uuid.uuid4())
    iso = lambda d: None if d is None else d.isoformat()
    with con:
        for m in sorted(months):
            d = months[m]
            con.execute('delete from months where year = ? and month = ?', (year, m))
            mid = uid()
            con.execute('insert into months(id, year, month, net_income, updated_at) values (?,?,?,?,?)',
                        (mid, year, m, round(d['net_income'], 2), now))
            for section in ('fixed', 'credit', 'other'):
                for i, e in enumerate(d[section]):
                    con.execute('insert into entries(id, month_id, section, name, amount, paid, due_date, sort_order, created_at) values (?,?,?,?,?,?,?,?,?)',
                                (uid(), mid, section, e['name'], round(e['amount'], 2), 1 if e['paid'] else 0, iso(e['due']), i, now))
            for i, b in enumerate(d['budgets']):
                con.execute('insert into budgets(id, month_id, name, date_from, date_to, budget, spent, sort_order) values (?,?,?,?,?,?,?,?)',
                            (uid(), mid, b['name'], iso(b['d_from']), iso(b['d_to']), round(b['budget'], 2), round(b['spent'], 2), i))
            for c in d['cig']:
                con.execute('insert into cigarette_savings(id, month_id, entry_date, amount) values (?,?,?,?)',
                            (uid(), mid, iso(c['date'] or dt.date(year, m, 1)), round(c['amount'], 2)))
        if savings:
            con.execute('delete from savings_account')
            for i, sv in enumerate(savings):
                con.execute('insert into savings_account(id, entry_date, label, amount, sort_order) values (?,?,?,?,?)',
                            (uid(), iso(sv['date']), sv['label'], round(sv['amount'], 2), i))
        for name, loans in persons:
            con.execute('delete from persons where name = ?', (name,))
            pid = uid()
            con.execute('insert into persons(id, name, created_at) values (?,?,?)', (pid, name, now))
            for l in loans:
                con.execute('insert into loans(id, person_id, entry_date, description, amount, created_at) values (?,?,?,?,?,?)',
                            (uid(), pid, iso(l['date']), l['desc'], round(l['amount'], 2), now))
        # Vorlagen + Einstellungen aus dem letzten echten Monat ableiten
        if months and not a.no_templates:
            last = months[max(k for k in months if k not in filled)]
            if con.execute('select count(*) from recurring').fetchone()[0] == 0:
                order = 0
                for e in last['fixed']:
                    con.execute('insert into recurring(id, section, name, amount, due_day, active, sort_order) values (?,?,?,?,?,?,?)',
                                (uid(), 'fixed', e['name'], round(e['amount'], 2), None, 1, order)); order += 1
                order = 0
                for e in last['credit']:
                    con.execute('insert into recurring(id, section, name, amount, due_day, active, sort_order) values (?,?,?,?,?,?,?)',
                                (uid(), 'credit', e['name'], round(e['amount'], 2), e['due'].day if e['due'] else None, 1, order)); order += 1
                order = 0
                for b in last['budgets']:
                    if b['name'].lower().startswith('woche'): continue
                    con.execute('insert into recurring(id, section, name, amount, due_day, active, sort_order) values (?,?,?,?,?,?,?)',
                                (uid(), 'budget', b['name'], round(b['budget'], 2), None, 1, order)); order += 1
            week = next((b['budget'] for b in last['budgets'] if b['name'].lower().startswith('woche')), 50.0)
            for k, v in (('period_start_day', str(a.start_day)), ('default_week_budget', str(week)), ('net_income', str(round(last['net_income'], 2)))):
                con.execute('insert or replace into settings(key, value) values (?,?)', (k, v))
    con.execute('vacuum')
    con.close()
    n_entries = sum(len(d[s]) for d in months.values() for s in ('fixed', 'credit', 'other'))
    con = sqlite3.connect(str(out_path))
    n_rec = con.execute('select count(*) from recurring').fetchone()[0]
    st = dict(con.execute('select key, value from settings').fetchall())
    con.close()
    print(f'OK: {len(months)} Monate ({len(filled)} ergänzt: {filled}), {n_entries} Einträge, '
          f'{sum(len(d["budgets"]) for d in months.values())} Budgets, {len(savings)} Sparkonto-Zeilen, '
          f'{len(persons)} Personen, {n_rec} Vorlagen, Einstellungen {st} -> {out_path}')

if __name__ == '__main__':
    main()
