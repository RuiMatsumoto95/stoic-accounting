"""Two-connection checks against a disposable, empty stage 2 database on localhost."""

import argparse
import itertools
import json
import os
import queue
import subprocess
import threading
import time
from contextlib import ExitStack
from uuid import uuid4


def literal(value):
    return "'" + str(value).replace("'", "''") + "'"


def sql_args(*values):
    return ", ".join(literal(value) for value in values)


class Session:
    markers = itertools.count()

    def __init__(self, psql, port, role="postgres"):
        self.process = subprocess.Popen(
            [psql, "-XAtq", "-h", "127.0.0.1", "-p", str(port), "-U", role, "-d", "csv_import_stage2_verify",
             "-v", "VERBOSITY=terse"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding="utf-8", env={**os.environ, "PGCLIENTENCODING": "UTF8"},
        )
        self.lines = queue.Queue()
        threading.Thread(target=self.read_output, daemon=True).start()

    def read_output(self):
        for line in self.process.stdout:
            self.lines.put(line.rstrip())
        self.lines.put(None)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        if self.process.poll() is None:
            self.process.stdin.close()
            try:
                self.process.wait(timeout=4)
            except subprocess.TimeoutExpired:
                self.process.terminate()
                self.process.wait(timeout=4)
        self.process.stdout.close()

    def start(self, sql):
        mark = f"CHECK_{next(self.markers)}"
        self.process.stdin.write(sql.strip().rstrip(";") + f";\n\\echo {mark} :SQLSTATE\n")
        self.process.stdin.flush()
        return mark

    def finish(self, mark, state="00000", message=None):
        output = []
        while True:
            line = self.lines.get(timeout=20)
            if line is None:
                if state == "disconnect" and any("FATAL:" in row for row in output):
                    return None
                raise AssertionError(f"Session closed while waiting for {mark}: {output}")
            if line.startswith(mark + " "):
                actual = line.split()[1]
                if actual != state or (message and not any(message in row for row in output)):
                    raise AssertionError(f"Expected {state} {message or ''}, got {actual}: {output}")
                rows = [row for row in output if row and not row.startswith(("NOTICE:", "ERROR:", "WARNING:"))]
                return rows[0] if len(rows) == 1 else rows
            output.append(line)

    def run(self, sql, state="00000", message=None):
        return self.finish(self.start(sql), state, message)

    def json(self, sql):
        result = self.run(sql)
        return json.loads(result) if result else None

    def rejects(self, sql, code):
        self.run(sql, "P0001", code)


class Fixture:
    def __init__(self, admin):
        self.admin = admin
        created = admin.json(f"select public.create_company({sql_args('CSV sync ' + uuid4().hex, 'CORPORATION', 'EXEMPT', '2099-01-01', '2099-12-31')})")
        self.company = created["company_id"]
        self.period = created["period_id"]
        self.next_period = admin.run(f"insert into public.fiscal_periods(company_id,name,start_date,end_date,is_current) "
                                     f"values ({sql_args(self.company, '2098', '2098-01-01', '2098-12-31')},false) returning id")
        self.debit = admin.run(f"select id from public.accounts where company_id = {literal(self.company)} and code = '100'")
        self.credit = admin.run(f"select id from public.accounts where company_id = {literal(self.company)} and code = '700'")
        self.lines = literal(json.dumps([
            {"side": "DEBIT", "account_id": self.debit, "amount": "12"},
            {"side": "CREDIT", "account_id": self.credit, "amount": "12"},
        ]))

    def rows(self, description):
        return literal(json.dumps([{"source_row": 1, "raw_date": "2099-03-01", "raw_description": description,
                                    "raw_debit_amount": 10, "predicted_account_id": self.debit,
                                    "counter_account_id": self.credit}]))

    def stage(self, description):
        return f"select public.stage_csv_import({sql_args(self.company, self.period, uuid4(), uuid4().hex * 2)}," \
               f"1, '{{}}', {self.rows(description)}, null)"

    def batch(self, description):
        batch = self.admin.run(self.stage(description))
        row = self.admin.run(f"select id from public.import_staging where csv_import_batch_id = {literal(batch)}")
        return batch, row

    def begin_upload(self, upload, digest):
        return f"select public.begin_csv_import_upload({sql_args(self.company, self.period, upload, digest)}, 1, '{{}}', 1, 1)"

    def append(self, upload):
        return f"select public.append_csv_import_upload_chunk({sql_args(self.company, upload)}, 0, {self.rows('upload')})"

    def manual(self, period=None, date="2099-03-01"):
        return f"select public.create_journal_entry({sql_args(period or self.period, date, 'manual')}, null, {self.lines})"

    def enqueue(self, batch, row):
        return f"select public.enqueue_csv_import_job({sql_args(self.company, self.period, batch)}, " \
               f"array[{literal(row)}]::uuid[], null, 0, {literal(uuid4())})"

    def register(self, batch, row):
        return f"select public.import_staging_entries({sql_args(self.company, self.period, batch)}, array[{literal(row)}]::uuid[], null)"

    def cancel(self, job):
        return f"select public.cancel_csv_import_job({sql_args(self.company, job)})"

    def snapshot(self, job):
        return self.admin.json(f"""select jsonb_build_array(j.status, j.error_code, b.committed_at is not null,
            (select count(*) from public.journal_entries where csv_import_batch_id = b.id),
            (select count(*) from public.csv_import_result_rows where batch_id = b.id))
            from public.csv_import_jobs j join public.csv_import_batches b on b.id = j.batch_id
            where j.id = {literal(job)}""")

    def related_counts(self, batch):
        return self.admin.json(f"""
            with entries as (select id from public.journal_entries where csv_import_batch_id = {literal(batch)})
            select jsonb_build_array(
            (select count(*) from public.journal_lines l join entries e on e.id = l.entry_id),
            (select count(*) from public.journal_entry_versions v join entries e on e.id = v.entry_id),
            (select count(*) from public.import_staging where csv_import_batch_id = {literal(batch)} and is_processed))
            """)


def waiting(admin, pid):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        if admin.run(f"select exists(select from pg_stat_activity where pid = {int(pid)} and wait_event_type = 'Lock')") == "t":
            return
        time.sleep(0.04)
    raise AssertionError("The expected PostgreSQL lock wait was not observed")


def check_write_races(admin, first, second):
    f = Fixture(admin)
    other_company = Fixture(admin)
    batch, row = f.batch("queued target")
    other_batch, other_row = f.batch("same period, other batch")
    entry = admin.json(f.manual())["id"]
    upload, digest = uuid4(), uuid4().hex * 2
    admin.run(f.begin_upload(upload, digest))
    admin.run(f.append(upload))
    legacy = admin.run(f"insert into public.import_staging(company_id,raw_date) values ({literal(f.company)}, '2099-03-01') returning id")

    operations = {
        "manual create": f.manual(),
        "manual edit": f"select public.update_journal_entry({sql_args(entry, '2099-03-01', 'edited')}, null, {f.lines})",
        "legacy staging": f.stage("legacy"),
        "legacy adoption": f"select public.adopt_legacy_csv_import({sql_args(f.company, f.period, uuid4())}, array[{literal(legacy)}]::uuid[])",
        "upload begin": f.begin_upload(uuid4(), uuid4().hex * 2),
        "upload commit": f"select public.commit_csv_import_upload({sql_args(f.company, f.period, upload, digest)}, null)",
        "staging edit": f"select public.edit_csv_import_staging_row({sql_args(f.company, batch, row)}, '{{\"raw_debit_amount\":13}}')",
        "staging exclude": f"select public.exclude_csv_import_entry({sql_args(f.company, batch, row)})",
        "staging discard": f"select public.discard_csv_import_batch({sql_args(f.company, batch)})",
        "same batch synchronous": f.register(batch, row),
        "same period synchronous": f.register(other_batch, other_row),
    }
    for label, operation in operations.items():
        first.run("begin")
        first.run(operation)
        second.rejects(f.enqueue(batch, row), "CSV_IMPORT_OPERATION_BUSY")
        first.run("rollback")

        second.run("begin")
        job = second.json(f.enqueue(batch, row))["id"]
        first.rejects(operation, "CSV_IMPORT_OPERATION_BUSY")
        second.run("commit")
        first.rejects(operation, "CSV_IMPORT_IN_PROGRESS")
        assert second.json(f.cancel(job))["status"] == "CANCELLED", label
        print(f"PASS {label}: operation first / uncommitted enqueue / committed enqueue")

    second.run("begin")
    rolled_back_job = second.json(f.enqueue(batch, row))["id"]
    second.run("rollback")
    assert first.json(f.cancel(rolled_back_job)) is None
    job = second.json(f.enqueue(batch, row))["id"]
    another_job = first.json(f.enqueue(other_batch, other_row))["id"]
    assert another_job != job
    first.run(f.manual(f.next_period, "2098-03-01"))
    first.run(other_company.manual())
    assert first.json(f.append(upload))["already_received"]
    second.json(f.cancel(job))
    first.json(f.cancel(another_job))
    print("PASS enqueue rollback, different batch enqueue, other period/company and chunk append")

    first.run("begin isolation level repeatable read")
    first.rejects(f.stage("fixed snapshot"), "CSV_IMPORT_ISOLATION_REQUIRED")
    first.run("rollback")
    print("PASS legacy staging preserves the fixed-snapshot business error")


def check_worker(admin, first, second, connect):
    lock_key = "hashtext('csv_import_local_fixture'), 0"
    admin.run(f"""create function public.csv_import_local_fixture_gate() returns trigger language plpgsql as $$
    begin
      if new.description = tg_argv[0] then perform pg_advisory_xact_lock({lock_key}); end if;
      return null;
    end $$;
    create trigger csv_import_local_fixture_gate after insert on public.journal_entries
    for each row execute function public.csv_import_local_fixture_gate('wait for verification');
    create constraint trigger csv_import_local_fixture_deferred after insert on public.journal_entries
    deferrable initially deferred for each row
    execute function public.csv_import_local_fixture_gate('wait during deferred validation')""")

    f = Fixture(admin)
    batch, row = f.batch("cancel before claim")
    job = first.json(f.enqueue(batch, row))["id"]
    first.run("begin")
    assert first.json(f.cancel(job))["status"] == "CANCELLED"
    with connect("csv_import_worker") as worker:
        worker.run("CALL public.csv_import_worker_tick()")
    first.run("commit")
    assert f.snapshot(job) == ["CANCELLED", None, False, 0, 0]

    batch, row = f.batch("claim before cancel")
    job = first.json(f.enqueue(batch, row))["id"]
    with connect("csv_import_worker") as worker:
        worker.run("select pg_advisory_lock(hashtext('stoic.csv_import_worker'), 0)")
        worker.run("begin")
        assert worker.run("select public.csv_import_worker_claim()") == job
        first_pid = first.run("select pg_backend_pid()")
        cancellation = first.start(f.cancel(job))
        waiting(admin, first_pid)
        worker.run("commit")
        assert json.loads(first.finish(cancellation))["status"] == "RUNNING"
        worker.run(f"select public.csv_import_worker_run({literal(job)})")
    assert f.snapshot(job) == ["SUCCEEDED", None, True, 1, 1]
    print("PASS cancellation and claim in both orders")

    for mode in ("success", "timeout", "deferred timeout", "query cancel", "disconnect"):
        description = "wait during deferred validation" if mode == "deferred timeout" else "wait for verification"
        batch, row = f.batch(description)
        job = first.json(f.enqueue(batch, row))["id"]
        admin.run(f"select pg_advisory_lock({lock_key})")
        with connect("csv_import_worker") as worker:
            assert worker.run("show statement_timeout") == "5min"
            if mode in ("timeout", "deferred timeout"):
                worker.run("set statement_timeout = '2s'")
            pid = worker.run("select pg_backend_pid()")
            tick = worker.start("CALL public.csv_import_worker_tick()")
            waiting(second, pid)
            assert f.snapshot(job) == ["RUNNING", None, False, 0, 0]
            assert f.related_counts(batch) == [0, 0, 0]
            if mode == "success":
                admin.run(f"select pg_advisory_unlock({lock_key})")
                worker.finish(tick)
                assert f.snapshot(job) == ["SUCCEEDED", None, True, 1, 1]
            elif mode in ("timeout", "deferred timeout"):
                worker.finish(tick)
                assert f.snapshot(job) == ["FAILED", "CSV_IMPORT_WORKER_TIMEOUT", False, 0, 0]
                admin.run(f"select pg_advisory_unlock({lock_key})")
            elif mode == "query cancel":
                assert admin.run(f"select pg_cancel_backend({int(pid)})") == "t"
                worker.finish(tick)
                assert f.snapshot(job) == ["FAILED", "CSV_IMPORT_WORKER_QUERY_CANCELLED", False, 0, 0]
                admin.run(f"select pg_advisory_unlock({lock_key})")
            else:
                with connect("csv_import_worker") as recovery:
                    recovery.run("CALL public.csv_import_worker_tick()")
                    assert f.snapshot(job) == ["RUNNING", None, False, 0, 0]
                    assert admin.run(f"select pg_terminate_backend({int(pid)}, 5000)") == "t"
                    worker.finish(tick, "disconnect")
                    assert f.snapshot(job) == ["RUNNING", None, False, 0, 0]
                    recovery.run("CALL public.csv_import_worker_tick()")
                    assert f.snapshot(job) == ["FAILED", "CSV_IMPORT_WORKER_ABORTED", False, 0, 0]
                admin.run(f"select pg_advisory_unlock({lock_key})")
        assert f.related_counts(batch) == ([2, 1, 1] if mode == "success" else [0, 0, 0])
        print(f"PASS actual worker CALL: {mode}")

    for mode in ("close first", "import before close", "reopen first", "import before reopen"):
        f = Fixture(admin)
        admin.run(f"select public.create_journal_entry({sql_args(f.next_period, '2098-03-01', 'previous period')}, null, {f.lines})")
        admin.run(f"select public.close_fiscal_period({literal(f.next_period)})")
        admin.run(f.manual())
        description = "wait for verification" if mode == "import before close" else "period race"
        batch, row = f.batch(description)
        job = first.json(f.enqueue(batch, row))["id"]
        close_sql = f"select public.close_fiscal_period({literal(f.period)})"
        reopen_sql = f"select public.reopen_fiscal_period({literal(f.period)})"
        if mode != "import before close":
            second.run(close_sql)
        if mode == "reopen first":
            second.run(reopen_sql)
        with connect("csv_import_worker") as worker:
            if mode == "import before close":
                admin.run(f"select pg_advisory_lock({lock_key})")
                pid = worker.run("select pg_backend_pid()")
                tick = worker.start("CALL public.csv_import_worker_tick()")
                waiting(admin, pid)
                pid = second.run("select pg_backend_pid()")
                close = second.start(close_sql)
                waiting(admin, pid)
                admin.run(f"select pg_advisory_unlock({lock_key})")
                worker.finish(tick)
                second.finish(close)
            else:
                worker.run("CALL public.csv_import_worker_tick()")
        if mode == "import before reopen":
            second.run(reopen_sql)
        if mode in ("close first", "import before reopen"):
            assert f.snapshot(job) == ["FAILED", "PERIOD_CLOSED", False, 0, 0]
        else:
            assert f.snapshot(job) == ["SUCCEEDED", None, True, 1, 1]
        print(f"PASS fiscal-period operation: {mode}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--psql", default="psql")
    parser.add_argument("--port", type=int, required=True)
    args = parser.parse_args()

    def connect(role="postgres"):
        return Session(args.psql, args.port, role)

    with ExitStack() as stack:
        admin, first, second = [stack.enter_context(connect()) for _ in range(3)]
        assert admin.run("select count(*) from public.companies") == "0", "Use an empty, disposable verification database"
        admin.run("update public.csv_import_background_settings set csv_import_background_enabled = true")
        for session in (first, second):
            session.run("set statement_timeout = '6s'")
        check_write_races(admin, first, second)
        check_worker(admin, first, second, connect)
    print("TEST RESULT: ALL PASSED (CSV import concurrency and worker CALL)")


if __name__ == "__main__":
    main()
