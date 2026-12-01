-- Restockk update 21 (27 Nov 2026): Tortilla is sold as a whole box of 12 packets
--  Outlets see "Tortilla (Box of 12 pkt)" with unit "Box". Tally names and Tally units are not changed.
-- Run in Supabase: SQL Editor -> paste ALL of this -> Run. Safe to run again.

update public.items
   set name = 'Tortilla (Box of 12 pkt)', outlet_unit = 'Box', updated_at = now()
 where public.item_group(name, unit) in ('tortilla', 'tortilla (box of 12 pkt)');

-- check: the Tortilla items, their name for outlets and unit
select tally_name, name as name_for_outlets, outlet_unit, unit as tally_unit, stock_qty
  from public.items
 where public.item_group(name, unit) = 'tortilla (box of 12 pkt)'
 order by tally_name;
