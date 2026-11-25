# RetailStock — Inventory Management System

Starter MVP website for a single-location retail warehouse, built with Next.js + Supabase.

## Features included
- Email/password login using Supabase Auth
- Dashboard summary (stock, product count, low stock, empty stock, inventory value)
- Product master data (SKU, optional barcode, category, selling price, min stock, expiry flag)
- Stock receiving with supplier, batch, unit cost and expiry date
- Stock issuing using FEFO (earliest expiry first; expired batches excluded)
- Expiry monitoring by batch
- Stock movement history on dashboard
- Role-based RLS foundation (`admin` and `staff`)

## Requirements
- Node.js 20.9+ recommended
- A Supabase project

## Setup
1. Create a new Supabase project.
2. Open Supabase **SQL Editor** and run the complete file `supabase/schema.sql`.
3. In Supabase **Authentication > Users**, create your first account.
4. Copy that user's UUID and promote it to admin in SQL Editor:

   ```sql
   update public.profiles set role = 'admin' where id = 'YOUR-USER-UUID';
   ```

5. Copy `.env.example` to `.env.local` and fill in:

   ```env
   NEXT_PUBLIC_SUPABASE_URL=https://YOUR_PROJECT.supabase.co
   NEXT_PUBLIC_SUPABASE_ANON_KEY=YOUR_SUPABASE_ANON_OR_PUBLISHABLE_KEY
   ```

   Use the publishable/anon key only. Never put a `service_role` key in a browser app.

6. Install dependencies and run:

   ```bash
   npm install
   npm run dev
   ```

7. Open http://localhost:3000 and log in with the account created above.

## First-use workflow
1. Create product categories in Supabase table editor (`categories`).
2. Create suppliers in Supabase table editor (`suppliers`) if needed.
3. Add products from the website's **Data Produk** page.
4. Receive stock from **Barang Masuk**. This creates a stock batch and movement record atomically.
5. Issue stock from **Barang Keluar**. The database allocates quantity by FEFO.

## Notes / current MVP scope
- Barcode scanners that behave like a keyboard can type into the barcode field; camera-based scanning is not implemented yet.
- Category and supplier maintenance screens are not included yet; add initial records in Supabase Table Editor.
- Product editing, CSV/Excel export, printable reports, stock adjustment UI, and multi-user admin management are not included yet.
- Test RLS with separate admin and staff accounts before operational use. This is a starter implementation, not a substitute for a production security review.
- Stock is stored at batch level. `stock_summary` calculates totals from batch balances; there is no duplicated stock counter to drift out of sync.
