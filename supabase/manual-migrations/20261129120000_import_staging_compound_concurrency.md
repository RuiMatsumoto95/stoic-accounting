# 複合仕訳の削除と本登録の同時実行テスト

**未実施。** 段階1を適用した検証専用DBで、トランザクションを開いたまま操作できる独立した2接続 A・B を使います。通常のテストと違い、競合後の状態を確認するためコミットします。架空データだけを入れた検証DBで実施してください。

## 1. 準備

接続Aで次を1回実行します。すでに同名の検証会社があれば、別の検証DBを使ってください。

```sql
do $setup$
declare
  v_company uuid;
  v_debit uuid;
  v_credit uuid;
  v_group uuid;
  v_label text;
begin
  insert into public.companies (name, kind) values ('複合仕訳競合テスト専用', 'CORPORATION')
  returning id into v_company;
  insert into public.fiscal_periods (company_id, name, start_date, end_date, is_current)
  values (v_company, '競合テスト期', '2099-01-01', '2099-12-31', false);
  insert into public.accounts (company_id, code, name, type)
  values (v_company, 'T1', '競合テスト借方', 'ASSET') returning id into v_debit;
  insert into public.accounts (company_id, code, name, type)
  values (v_company, 'T2', '競合テスト貸方', 'REVENUE') returning id into v_credit;

  foreach v_label in array array['削除が先', '本登録が先'] loop
    v_group := gen_random_uuid();
    insert into public.import_staging
      (company_id, raw_date, raw_description, raw_debit_amount, raw_credit_amount,
       predicted_account_id, counter_account_id, entry_group_id, group_seq, group_line_count)
    values
      (v_company, '2099-04-01', v_label, 37, 0, v_debit, null, v_group, 1, 2),
      (v_company, '2099-04-01', v_label, 0, 37, null, v_credit, v_group, 2, 2);
  end loop;
end;
$setup$;

select s.raw_description, s.company_id, p.id as period_id, s.entry_group_id,
       array_agg(s.id order by s.group_seq) as staging_ids
from public.import_staging s
join public.companies c on c.id = s.company_id
join public.fiscal_periods p on p.company_id = c.id and p.name = '競合テスト期'
where c.name = '複合仕訳競合テスト専用'
group by s.raw_description, s.company_id, p.id, s.entry_group_id
order by s.raw_description;
```

出力された会社ID・期ID・グループID・中間行IDの配列（`{...}` の形式）を以下のSQLに代入します。

## 2. 削除が先

1. 接続Aで `begin;` を実行します。次の削除が2行に作用したことを確認し、トランザクションを開いたままにします。

   ```sql
   delete from public.import_staging
   where company_id = '<会社ID>'::uuid and entry_group_id = '<削除が先のグループID>'::uuid
     and is_processed is false;
   ```

2. 接続Bで本登録を実行します。Aが保持する行ロックで待つことを確認します。

   ```sql
   select public.import_staging_entries('<期ID>'::uuid, '<削除が先の中間行ID配列>'::uuid[]);
   ```

3. 接続Aで `commit;` を実行します。接続Bは `P0001 / INVALID_STAGING_ROWS` を返し、中間行は0行、仕訳も0件になることが期待結果です。

## 3. 本登録が先

1. 接続Aで `begin;` を実行して次の本登録を行います。戻り値が `1` であることを確認し、トランザクションを開いたままにします。

   ```sql
   select public.import_staging_entries('<期ID>'::uuid, '<本登録が先の中間行ID配列>'::uuid[]);
   ```

2. 接続Bで次の削除を実行します。Aが保持する行ロックで待つことを確認します。

   ```sql
   delete from public.import_staging
   where company_id = '<会社ID>'::uuid and entry_group_id = '<本登録が先のグループID>'::uuid
     and is_processed is false;
   ```

3. 接続Aで `commit;` を実行します。Bの削除は条件の再評価後に0行となり、仕訳1件、明細2行、処理済みの中間行2行が残ることが期待結果です。

## 4. 結果の照合

```sql
select raw_description, count(*) as staging_rows,
       count(*) filter (where is_processed) as processed_rows
from public.import_staging
where company_id = '<会社ID>'::uuid
  and entry_group_id in ('<削除が先のグループID>'::uuid, '<本登録が先のグループID>'::uuid)
group by raw_description;

select e.description, count(l.id) as journal_lines
from public.journal_entries e
left join public.journal_lines l on l.entry_id = e.id
where e.period_id = '<期ID>'::uuid and e.description in ('削除が先', '本登録が先')
group by e.id, e.description;
```

結果は両方とも「本登録が先」の1件だけを返し、中間行・明細はそれぞれ2行です。各ケースの待機の有無と、COMMIT後の結果を記録してください。
