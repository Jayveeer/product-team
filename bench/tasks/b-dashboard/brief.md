# Orders dashboard for Bramble & Co. Bakery

Hello! We're **Bramble & Co.**, a small bakery. Our online shop lets us export
our orders as a file, and I've attached the latest export as `data.json`
(October and November 2026). I'd like a simple dashboard page where I can look
through the orders and see how we're going, instead of scrolling through a
spreadsheet.

It only needs to run on my computer for now – please include a short README
with the one command to start it and the address to open. It should read the
orders from the `data.json` file (I'll swap in a newer export later, same
format), so please don't copy the orders into the code.

## What's in the file

Each order has:

- `id` – order number, e.g. `"ORD-1001"` (higher number = placed later)
- `date` – the order date, e.g. `"2026-10-03"`
- `customer` – customer name
- `email` – customer email (not every order has one)
- `category` – one of `Cakes`, `Bread`, `Pastries`, `Catering`
- `status` – one of `Paid`, `Pending`, `Refunded`, `Cancelled`
- `amount` – order total in Australian dollars, e.g. `42.5` (some are `0` –
  free replacements)
- `notes` – optional note from the customer (not every order has one)

## What I want to see

### Summary (at the top)

Four figures, always for the orders currently showing (so they change when I
filter):

1. **Orders** – how many orders are showing, as a plain number (e.g. "60";
   "0" when nothing matches).
2. **Revenue** – the total of the **Paid** orders only (Pending, Refunded and
   Cancelled don't count), e.g. "$4,321.50" ("$0.00" if none).
3. **Average sale** – Revenue divided by the number of Paid orders, in dollars
   and cents (rounded to the nearest cent, e.g. "$96.03"). If there are no
   Paid orders showing, show "—" instead of a number.
4. **Awaiting payment** – how many Pending orders, and their total, written
   exactly like this: "3 orders · $185.00", "1 order · $42.50", and
   "0 orders · $0.00" when there are none.

### Filters

- **Status**: All (default), Paid, Pending, Refunded, Cancelled
- **Category**: All (default), Cakes, Bread, Pastries, Catering
- **From** and **To** dates (both optional, and both days included). If From
  is after To, tell me ("The From date must be on or before the To date.") and
  don't show any orders until I fix it (the summary then shows 0 orders).
- **Search** box that finds orders by customer name – any part of the name,
  capitals don't matter.
- All the filters work together (e.g. Paid + Cakes + a date range).
- A **Clear filters** button that puts everything back to the start.

### Orders table

Columns: Order, Date, Customer, Category, Status, Amount.

- Start with the newest orders at the top (sorted by Date, newest first, and
  shown that way on the Date heading). Orders on the same date: the higher
  order number first.
- I can click the **Date**, **Customer** and **Amount** column headings to
  sort by that column; clicking the same heading again reverses the order.
  Make it obvious which column it's sorted by and which way – and people
  using screen readers should be told which column is sorted and which way
  too. Clicking a new heading sorts Customer A to Z, Amount smallest to
  largest, and Date newest first. Because the page opens sorted by Date
  (newest first), clicking Date straight away switches to oldest first.
- When two orders tie on the column I sorted by, put the higher order number
  first, whichever way the column is sorted.
- Show money like `$1,234.50` (always two decimals, so a free order is
  `$0.00`) and dates like `3 Oct 2026`.
- Missing emails or notes shouldn't break anything or show "undefined".
- Statuses should be easy to tell apart at a glance, but not by colour alone.

### When there's nothing to show

- If no orders match the filters, show "No orders match these filters." with
  a Clear filters button, instead of an empty table.
- While the file is loading, show "Loading orders…".
- If the file can't be loaded or isn't valid, show "Sorry, we couldn't load
  the orders. Please refresh the page to try again." – not a blank page.

## Look and feel

Simple and tidy, warm bakery colours are welcome. I mostly use it on my laptop
but I check it on my phone too, so the page must still be usable on a phone
(the table can scroll sideways inside its own box, but the page itself
shouldn't). It needs to work in Safari and Chrome. No outside services or
trackers please – this is our customers' information.
