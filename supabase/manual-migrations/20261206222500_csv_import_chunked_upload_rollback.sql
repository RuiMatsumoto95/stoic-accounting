-- 旧アプリへ切り戻し、送信中件数を確認してからブロック全体を1回で実行する。
begin;

drop function public.read_csv_import_uploads(uuid);
drop function public.discard_csv_import_upload(uuid, uuid);
drop function public.commit_csv_import_upload(uuid, uuid, uuid, text, uuid);
drop function public.append_csv_import_upload_chunk(uuid, uuid, integer, jsonb);
drop function public.begin_csv_import_upload(uuid, uuid, uuid, text, integer, integer[], integer, integer);
drop function public.lock_csv_import_upload_target(uuid, uuid, text);
drop table public.csv_import_upload_rows, public.csv_import_upload_chunks, public.csv_import_uploads;

notify pgrst, 'reload schema';
commit;
