-- KERNL Pro intro trial tier (run once in Supabase SQL editor)
-- profiles.tier already stores text; allow 'trial' alongside free and pro.

comment on column public.profiles.tier is
  'free = no active subscription, trial = App Store introductory week (library only), pro = paid Pro.';

-- Optional: if you added a check constraint on tier earlier, widen it:
-- alter table public.profiles drop constraint if exists profiles_tier_check;
-- alter table public.profiles add constraint profiles_tier_check
--   check (tier in ('free', 'pro', 'trial'));