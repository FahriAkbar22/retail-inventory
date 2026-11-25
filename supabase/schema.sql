-- RETAILSTOCK: Supabase schema for single-warehouse retail inventory
-- Run this file once in Supabase SQL Editor on a NEW project.
-- Uses batch-level inventory, cost tracking, expiry tracking and FEFO issuing.

create extension if not exists pgcrypto;

-- 1) USER PROFILES
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default 'Pengguna',
  role text not null default 'staff' check (role in ('admin','staff')),
  created_at timestamptz not null default now()
);

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles(id, full_name)
  values (new.id, coalesce(new.raw_user_meta_data ->> 'full_name', 'Pengguna'))
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute function public.handle_new_user();

-- 2) MASTER DATA
create table if not exists public.categories (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  description text,
  created_at timestamptz not null default now()
);

create table if not exists public.suppliers (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  contact_person text,
  phone text,
  address text,
  created_at timestamptz not null default now()
);

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  sku text not null unique,
  barcode text unique,
  name text not null,
  category_id uuid references public.categories(id) on delete set null,
  brand text,
  unit text not null default 'pcs',
  selling_price numeric(14,2) not null default 0 check (selling_price >= 0),
  min_stock numeric(14,3) not null default 0 check (min_stock >= 0),
  has_expiry boolean not null default false,
  description text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists idx_products_name on public.products(name);
create index if not exists idx_products_category on public.products(category_id);

create or replace function public.set_updated_at()
returns trigger language plpgsql set search_path = '' as $$
begin new.updated_at = now(); return new; end;
$$;
drop trigger if exists products_updated_at on public.products;
create trigger products_updated_at before update on public.products
for each row execute function public.set_updated_at();

-- 3) INVENTORY BATCHES: each receipt creates a separate batch/cost/expiry record
create table if not exists public.stock_batches (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id),
  supplier_id uuid references public.suppliers(id) on delete set null,
  batch_number text,
  initial_quantity numeric(14,3) not null check (initial_quantity > 0),
  remaining_quantity numeric(14,3) not null check (remaining_quantity >= 0),
  unit_cost numeric(14,2) not null check (unit_cost >= 0),
  expiry_date date,
  received_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create index if not exists idx_batches_product on public.stock_batches(product_id);
create index if not exists idx_batches_expiry on public.stock_batches(expiry_date);

-- 4) MOVEMENT LEDGER: append-only movement history
create table if not exists public.stock_movements (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id),
  batch_id uuid not null references public.stock_batches(id),
  movement_type text not null check (movement_type in ('in','out','adjustment_in','adjustment_out')),
  quantity numeric(14,3) not null check (quantity > 0),
  unit_cost numeric(14,2) not null default 0 check (unit_cost >= 0),
  reference_number text,
  notes text,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now()
);
create index if not exists idx_movements_product on public.stock_movements(product_id);
create index if not exists idx_movements_date on public.stock_movements(created_at desc);

create table if not exists public.stock_adjustments (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id),
  batch_id uuid references public.stock_batches(id),
  system_quantity numeric(14,3) not null,
  physical_quantity numeric(14,3) not null check (physical_quantity >= 0),
  difference numeric(14,3) generated always as (physical_quantity - system_quantity) stored,
  reason text not null,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now()
);

-- 5) ROLE HELPER
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.role = 'admin'
  );
$$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to authenticated;

-- 6) ROW LEVEL SECURITY
alter table public.profiles enable row level security;
alter table public.categories enable row level security;
alter table public.suppliers enable row level security;
alter table public.products enable row level security;
alter table public.stock_batches enable row level security;
alter table public.stock_movements enable row level security;
alter table public.stock_adjustments enable row level security;

drop policy if exists profiles_read_self_or_admin on public.profiles;
create policy profiles_read_self_or_admin on public.profiles for select to authenticated
using (id = (select auth.uid()) or public.is_admin());
drop policy if exists profiles_admin_update on public.profiles;
create policy profiles_admin_update on public.profiles for update to authenticated
using (public.is_admin()) with check (public.is_admin());

drop policy if exists categories_read on public.categories;
create policy categories_read on public.categories for select to authenticated using (true);
drop policy if exists categories_admin_all on public.categories;
create policy categories_admin_all on public.categories for all to authenticated
using (public.is_admin()) with check (public.is_admin());

drop policy if exists suppliers_read on public.suppliers;
create policy suppliers_read on public.suppliers for select to authenticated using (true);
drop policy if exists suppliers_admin_all on public.suppliers;
create policy suppliers_admin_all on public.suppliers for all to authenticated
using (public.is_admin()) with check (public.is_admin());

drop policy if exists products_read on public.products;
create policy products_read on public.products for select to authenticated using (true);
drop policy if exists products_admin_all on public.products;
create policy products_admin_all on public.products for all to authenticated
using (public.is_admin()) with check (public.is_admin());

drop policy if exists batches_read on public.stock_batches;
create policy batches_read on public.stock_batches for select to authenticated using (true);
drop policy if exists movements_read on public.stock_movements;
create policy movements_read on public.stock_movements for select to authenticated using (true);
drop policy if exists adjustments_read on public.stock_adjustments;
create policy adjustments_read on public.stock_adjustments for select to authenticated using (true);

-- 7) RECEIVE STOCK RPC. One call = batch + movement in one transaction.
create or replace function public.receive_stock(
  p_product_id uuid,
  p_quantity numeric,
  p_unit_cost numeric,
  p_expiry_date date default null,
  p_supplier_id uuid default null,
  p_batch_number text default null,
  p_reference_number text default null,
  p_notes text default null
)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare v_batch_id uuid; v_has_expiry boolean;
begin
  if auth.uid() is null then raise exception 'Silakan login terlebih dahulu'; end if;
  if not exists (select 1 from public.profiles where id=auth.uid() and role in ('admin','staff')) then raise exception 'Akses ditolak'; end if;
  if p_quantity is null or p_quantity <= 0 then raise exception 'Jumlah barang harus lebih dari 0'; end if;
  if p_unit_cost is null or p_unit_cost < 0 then raise exception 'Harga modal tidak valid'; end if;
  select has_expiry into v_has_expiry from public.products where id=p_product_id and is_active=true;
  if not found then raise exception 'Produk tidak ditemukan atau tidak aktif'; end if;
  if v_has_expiry and p_expiry_date is null then raise exception 'Tanggal kedaluwarsa wajib diisi'; end if;
  if p_expiry_date is not null and p_expiry_date < current_date then raise exception 'Tanggal kedaluwarsa sudah lewat'; end if;
  if p_supplier_id is not null and not exists(select 1 from public.suppliers where id=p_supplier_id) then raise exception 'Pemasok tidak ditemukan'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_product_id::text,0));
  insert into public.stock_batches(product_id,supplier_id,batch_number,initial_quantity,remaining_quantity,unit_cost,expiry_date)
  values(p_product_id,p_supplier_id,p_batch_number,p_quantity,p_quantity,p_unit_cost,p_expiry_date)
  returning id into v_batch_id;
  insert into public.stock_movements(product_id,batch_id,movement_type,quantity,unit_cost,reference_number,notes,created_by)
  values(p_product_id,v_batch_id,'in',p_quantity,p_unit_cost,p_reference_number,p_notes,auth.uid());
  return v_batch_id;
end;
$$;
revoke all on function public.receive_stock(uuid,numeric,numeric,date,uuid,text,text,text) from public;
grant execute on function public.receive_stock(uuid,numeric,numeric,date,uuid,text,text,text) to authenticated;

-- 8) ISSUE STOCK RPC. FEFO: earliest expiry first; expired batches are excluded.
create or replace function public.issue_stock(
  p_product_id uuid,
  p_quantity numeric,
  p_reference_number text default null,
  p_notes text default null
)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v_batch record; v_remaining numeric; v_available numeric; v_take numeric; v_result jsonb := '[]'::jsonb;
begin
  if auth.uid() is null then raise exception 'Silakan login terlebih dahulu'; end if;
  if not exists(select 1 from public.profiles where id=auth.uid() and role in ('admin','staff')) then raise exception 'Akses ditolak'; end if;
  if p_quantity is null or p_quantity <= 0 then raise exception 'Jumlah barang tidak valid'; end if;
  if not exists(select 1 from public.products where id=p_product_id and is_active=true) then raise exception 'Produk tidak ditemukan atau tidak aktif'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_product_id::text,0));
  select coalesce(sum(remaining_quantity),0) into v_available from public.stock_batches
  where product_id=p_product_id and (expiry_date is null or expiry_date >= current_date);
  if v_available < p_quantity then raise exception 'Stok tidak mencukupi. Tersedia: %, diminta: %',v_available,p_quantity; end if;
  v_remaining := p_quantity;
  for v_batch in select * from public.stock_batches
    where product_id=p_product_id and remaining_quantity>0 and (expiry_date is null or expiry_date>=current_date)
    order by expiry_date asc nulls last, received_at asc, id asc for update
  loop
    exit when v_remaining <= 0;
    v_take := least(v_batch.remaining_quantity,v_remaining);
    update public.stock_batches set remaining_quantity=remaining_quantity-v_take where id=v_batch.id;
    insert into public.stock_movements(product_id,batch_id,movement_type,quantity,unit_cost,reference_number,notes,created_by)
    values(p_product_id,v_batch.id,'out',v_take,v_batch.unit_cost,p_reference_number,p_notes,auth.uid());
    v_result := v_result || jsonb_build_array(jsonb_build_object('batch_id',v_batch.id,'quantity',v_take,'unit_cost',v_batch.unit_cost,'expiry_date',v_batch.expiry_date));
    v_remaining := v_remaining-v_take;
  end loop;
  return jsonb_build_object('success',true,'product_id',p_product_id,'total_quantity',p_quantity,'batches',v_result);
end;
$$;
revoke all on function public.issue_stock(uuid,numeric,text,text) from public;
grant execute on function public.issue_stock(uuid,numeric,text,text) to authenticated;

-- 9) STOCK ADJUSTMENT RPC. Admin only; initial_quantity remains original receipt quantity.
create or replace function public.adjust_stock(p_batch_id uuid,p_physical_quantity numeric,p_reason text)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare v_product_id uuid; v_batch public.stock_batches%rowtype; v_adjustment_id uuid; v_difference numeric;
begin
  if auth.uid() is null or not public.is_admin() then raise exception 'Hanya admin yang dapat melakukan koreksi stok'; end if;
  if p_physical_quantity is null or p_physical_quantity<0 then raise exception 'Jumlah fisik tidak valid'; end if;
  if p_reason is null or length(trim(p_reason))=0 then raise exception 'Alasan koreksi wajib diisi'; end if;
  select product_id into v_product_id from public.stock_batches where id=p_batch_id;
  if not found then raise exception 'Batch tidak ditemukan'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_product_id::text,0));
  select * into v_batch from public.stock_batches where id=p_batch_id for update;
  v_difference := p_physical_quantity-v_batch.remaining_quantity;
  insert into public.stock_adjustments(product_id,batch_id,system_quantity,physical_quantity,reason,created_by)
  values(v_product_id,p_batch_id,v_batch.remaining_quantity,p_physical_quantity,p_reason,auth.uid()) returning id into v_adjustment_id;
  update public.stock_batches set remaining_quantity=p_physical_quantity where id=p_batch_id;
  if v_difference<>0 then
    insert into public.stock_movements(product_id,batch_id,movement_type,quantity,unit_cost,reference_number,notes,created_by)
    values(v_product_id,p_batch_id,case when v_difference>0 then 'adjustment_in' else 'adjustment_out' end,abs(v_difference),v_batch.unit_cost,'ADJ-'||v_adjustment_id::text,p_reason,auth.uid());
  end if;
  return v_adjustment_id;
end;
$$;
revoke all on function public.adjust_stock(uuid,numeric,text) from public;
grant execute on function public.adjust_stock(uuid,numeric,text) to authenticated;

-- 10) DASHBOARD VIEW
create or replace view public.stock_summary with (security_invoker=true) as
select p.id as product_id,p.sku,p.barcode,p.name as product_name,p.unit,p.selling_price,p.min_stock,p.is_active,
  coalesce(sum(b.remaining_quantity),0) as total_stock,
  coalesce(sum(b.remaining_quantity) filter(where b.expiry_date is null or b.expiry_date>=current_date),0) as available_stock,
  coalesce(sum(b.remaining_quantity) filter(where b.expiry_date<current_date),0) as expired_stock,
  coalesce(sum(b.remaining_quantity) filter(where b.expiry_date>=current_date and b.expiry_date<=current_date+30),0) as expiring_soon_stock,
  coalesce(sum(b.remaining_quantity*b.unit_cost),0) as inventory_value,
  case when coalesce(sum(b.remaining_quantity) filter(where b.expiry_date is null or b.expiry_date>=current_date),0)=0 then 'out_of_stock'
       when coalesce(sum(b.remaining_quantity) filter(where b.expiry_date is null or b.expiry_date>=current_date),0)<=p.min_stock then 'low_stock'
       else 'normal' end as stock_status
from public.products p left join public.stock_batches b on b.product_id=p.id
group by p.id,p.sku,p.barcode,p.name,p.unit,p.selling_price,p.min_stock,p.is_active;

-- 11) GRANTS
 grant usage on schema public to authenticated;
 grant select on public.profiles,public.categories,public.suppliers,public.products,
   public.stock_batches,public.stock_movements,public.stock_adjustments,public.stock_summary to authenticated;
 grant insert,update,delete on public.categories,public.suppliers,public.products to authenticated;
-- RLS policies above still restrict master-data mutations to admins.

-- IMPORTANT: After creating your first user in Authentication > Users,
-- promote that account to admin from SQL Editor:
-- update public.profiles set role='admin' where id='YOUR-AUTH-USER-UUID';
