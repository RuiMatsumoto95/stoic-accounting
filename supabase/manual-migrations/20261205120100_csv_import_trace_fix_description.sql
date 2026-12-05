-- フェーズE修正パッチ：摘要なしの単純仕訳で journal_entries.description の NOT NULL 違反になる不具合の修正。
-- 変更SQL適用済みのDBに、ファイル全体を1回で実行する。権限・所有者は create or replace で維持される。
begin;

create or replace function public.register_csv_import_entries(
  p_company_id uuid, p_period_id uuid, p_batch_id uuid, p_staging_ids uuid[]
) returns jsonb
    language plpgsql
    SET search_path TO 'pg_catalog', 'public', 'pg_temp'
    AS $_$
declare
  v_entry_count integer := 0;
  r             record;
  s             public.import_staging%rowtype;
  v_group_count integer;
  v_expected_group_count integer;
  v_date        date;
  v_raw_date    text;
  v_description text;
  v_debit       numeric;
  v_credit      numeric;
  v_lines       jsonb;
  v_entry_id    uuid;
  v_state       text;
  v_message     text;
  v_ref         integer;
  v_source_row integer;
  v_stage_map jsonb;
  v_first_line integer;
  v_before_debit numeric := 0;
  v_before_credit numeric := 0;
begin
  -- バッチ・中間行・採番は呼び出し元でロックし、対象行の完全性もそこで確認する。
  for r in
    select id, entry_group_id, raw_description, source_row
      from (
        select st.id, st.entry_group_id, st.raw_description, st.source_row, u.ord,
               row_number() over (
                 partition by st.entry_group_id, case when st.entry_group_id is null then st.id end
                 order by u.ord
               ) as group_position
          from unnest(p_staging_ids) with ordinality as u(id, ord)
          join import_staging st on st.id = u.id
            and st.company_id = p_company_id and st.csv_import_batch_id = p_batch_id
      ) as ordered
     where group_position = 1
     order by ord
  loop
    v_entry_count := v_entry_count + 1;
    v_group_count := 0;
    v_expected_group_count := null;
    v_source_row := r.source_row;
    -- 摘要なしは空文字で保存する（journal_entries.description は NOT NULL）。
    v_description := coalesce(r.raw_description, '');
    v_lines := '[]'::jsonb;
    v_stage_map := '[]'::jsonb;

    begin
      if r.entry_group_id is not null then
        -- 元の摘要は中間表に残し、ヘッダーには単純仕訳と同じく摘要なしを空文字で保存する。
        select coalesce((
          select st.raw_description
            from import_staging st
           where st.entry_group_id = r.entry_group_id and st.id = any(p_staging_ids)
             and st.company_id = p_company_id and st.csv_import_batch_id = p_batch_id
             and nullif(btrim(st.raw_description), '') is not null
           order by st.group_seq
           limit 1
        ), '') into v_description;
      end if;

      for s in
        select st.* from import_staging st
         where st.company_id = p_company_id and st.csv_import_batch_id = p_batch_id
           and (st.id = r.id or (st.entry_group_id = r.entry_group_id and st.csv_import_excluded_at is null))
         order by st.group_seq
      loop
        v_source_row := s.source_row;
        v_debit := coalesce(s.raw_debit_amount, 0);
        v_credit := coalesce(s.raw_credit_amount, 0);

        if r.entry_group_id is not null then
          v_group_count := v_group_count + 1;
          if not (s.id = any(p_staging_ids)) then
            raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
              detail = '複合仕訳の全行を指定してください';
          end if;
          if v_group_count = 1 then
            v_expected_group_count := s.group_line_count;
          end if;
          if s.group_line_count is distinct from v_expected_group_count then
            raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
              detail = '複合仕訳の予定明細数が一致しません';
          end if;
          if s.group_seq is distinct from v_group_count then
            raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
              detail = '複合仕訳の明細順に欠番または重複があります';
          end if;
        end if;

        if v_group_count <= 1 then
          v_raw_date := s.raw_date;
          if v_raw_date is null or v_raw_date !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
            or not pg_input_is_valid(v_raw_date, 'date') then
            raise exception using errcode = 'P0001', message = 'INVALID_DATE';
          end if;
          v_date := v_raw_date::date;
        elsif s.raw_date is distinct from v_raw_date then
          raise exception using errcode = 'P0001', message = 'INVALID_DATE',
            detail = '複合仕訳内の日付が一致しません';
        end if;

        if r.entry_group_id is not null then
          if not (
            (v_debit > 0 and v_debit <> 'NaN'::numeric and s.predicted_account_id is not null
             and v_credit = 0 and s.counter_account_id is null and s.credit_sub_account_id is null)
            or (v_credit > 0 and v_credit <> 'NaN'::numeric and s.counter_account_id is not null
                and v_debit = 0 and s.predicted_account_id is null and s.debit_sub_account_id is null)
          ) then
            raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
              detail = '複合仕訳の各行には片側だけに科目と正の金額が必要です';
          end if;
        else
          if s.predicted_account_id is null or s.counter_account_id is null then
            raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
              detail = '借方科目・貸方科目が設定されていません';
          end if;
          if v_debit < 0 or v_credit < 0 then
            raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES';
          end if;
          if v_debit > 0 and v_credit > 0 and v_debit <> v_credit then
            raise exception using errcode = 'P0001', message = 'DEBIT_CREDIT_MISMATCH';
          end if;
          -- 従来の単純仕訳は片側だけに金額があれば両側に同じ額を使う。
          v_debit := case when v_debit > 0 then v_debit else s.raw_credit_amount end;
          v_credit := v_debit;
        end if;

        -- 補助科目の検査と反映は、独自形式や既存の未処理行を含む全形式に共通。
        if s.debit_sub_account_id is not null and not exists (
          select 1 from accounts a where a.id = s.debit_sub_account_id and a.company_id = s.company_id
            and a.parent_id = s.predicted_account_id
        ) then
          raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
            detail = '借方補助科目が指定された親科目または会社と一致しません';
        end if;
        if s.credit_sub_account_id is not null and not exists (
          select 1 from accounts a where a.id = s.credit_sub_account_id and a.company_id = s.company_id
            and a.parent_id = s.counter_account_id
        ) then
          raise exception using errcode = 'P0001', message = 'INVALID_JOURNAL_LINES',
            detail = '貸方補助科目が指定された親科目または会社と一致しません';
        end if;

        v_first_line := jsonb_array_length(v_lines) + 1;
        if r.entry_group_id is null or v_debit > 0 then
          v_lines := v_lines || jsonb_build_array(jsonb_build_object(
            'side', 'DEBIT', 'account_id', coalesce(s.debit_sub_account_id, s.predicted_account_id),
            'amount', v_debit::text, 'tax_code', s.debit_tax_code_id));
        end if;
        if r.entry_group_id is null or v_credit > 0 then
          v_lines := v_lines || jsonb_build_array(jsonb_build_object(
            'side', 'CREDIT', 'account_id', coalesce(s.credit_sub_account_id, s.counter_account_id),
            'amount', v_credit::text, 'tax_code', s.credit_tax_code_id));
        end if;
        v_stage_map := v_stage_map || jsonb_build_array(jsonb_build_object(
          'staging_id', s.id, 'source_row', case when s.source_row > 0 then s.source_row end,
          'first_line', v_first_line, 'last_line', jsonb_array_length(v_lines)));
        v_before_debit := v_before_debit + coalesce(v_debit, 0);
        v_before_credit := v_before_credit + coalesce(v_credit, 0);
      end loop;

      v_source_row := r.source_row;
      if r.entry_group_id is not null and v_group_count <> v_expected_group_count then
        raise exception using errcode = 'P0001', message = 'INVALID_STAGING_ROWS',
          detail = format('複合仕訳の明細が不足しています（予定 %s 行 / 存在 %s 行）', v_expected_group_count, v_group_count);
      end if;
      perform validate_journal_lines(v_lines);
      v_ref := next_reference_number(p_period_id);

      insert into journal_entries (period_id, date, description, reference_number, is_opening_balance,
        entry_origin, csv_import_batch_id)
      values (p_period_id, v_date, v_description, v_ref, false, 'CSV_IMPORT', p_batch_id)
      returning id into v_entry_id;

      perform insert_journal_lines(v_entry_id, v_lines);
      perform public.record_journal_entry_version(v_entry_id, 'CSV_IMPORT');

      -- 元行には、その中間行が生成した保存済み明細の金額だけを対応づける。
      insert into public.csv_import_result_rows
        (batch_id, company_id, source_row, staging_id, entry_id, entry_date, debit_amount, credit_amount, result)
      select p_batch_id, p_company_id, m.source_row, m.staging_id, e.id, e.date,
        coalesce(sum(l.amount) filter (where l.side = 'DEBIT'), 0),
        coalesce(sum(l.amount) filter (where l.side = 'CREDIT'), 0), 'SUCCESS'
      from jsonb_to_recordset(v_stage_map) m(staging_id uuid, source_row integer, first_line integer, last_line integer)
      join public.journal_entries e on e.id = v_entry_id and e.company_id = p_company_id
      join public.journal_lines l on l.entry_id = e.id and l.company_id = p_company_id
        and l.line_number between m.first_line and m.last_line
      group by m.source_row, m.staging_id, e.id, e.date;
    exception when others then
      get stacked diagnostics v_state = returned_sqlstate, v_message = message_text;
      if v_state <> 'P0001' or v_message not in ('INVALID_STAGING_ROWS', 'INVALID_DATE',
        'INVALID_JOURNAL_LINES', 'DEBIT_CREDIT_MISMATCH', 'INVALID_REFERENCE_NUMBER',
        'PERIOD_CLOSED', 'PERIOD_NOT_FOUND', 'OUT_OF_PERIOD', 'COMPANY_MISMATCH') then
        v_message := 'CSV_IMPORT_REGISTRATION_FAILED';
      end if;
      raise exception using errcode = 'P0001', message = v_message,
        detail = case when v_source_row > 0 then format('元CSVの行番号 %s', v_source_row) else '行番号不明' end;
    end;
  end loop;

  return jsonb_build_object('entry_count', v_entry_count,
    'before_debit', v_before_debit, 'before_credit', v_before_credit);
end;
$_$;

commit;
