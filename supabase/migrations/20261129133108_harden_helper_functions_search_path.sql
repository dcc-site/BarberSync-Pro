alter function public.now_wib() set search_path = public, pg_temp;
alter function public.today_wib() set search_path = public, pg_temp;
alter function public.gen_id(text) set search_path = public, pg_temp;
alter function public.norm_phone(text) set search_path = public, pg_temp;
