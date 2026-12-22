-- Ejecutar una vez en Supabase > SQL Editor
alter table public.monedas
  add column if not exists serie numeric[] not null default '{}',
  add column if not exists maximo numeric,
  add column if not exists minimo numeric,
  add column if not exists ref24 numeric,
  add column if not exists volumen numeric not null default 0,
  add column if not exists mercado text not null default 'estable',
  add column if not exists quedan int not null default 0,
  add column if not exists movida timestamptz not null default now();

create table if not exists public.minutos(
  moneda text, minuto timestamptz, precio numeric, primary key (moneda, minuto));
alter table public.minutos enable row level security;

-- Registra cada cambio de precio: ticks, compras, ventas y el panel del dueño
create or replace function public.registrar_precio() returns trigger
language plpgsql security definer set search_path = public as $$
declare v numeric := old.plata::numeric / old.stock; p numeric := new.plata::numeric / new.stock; s numeric[];
begin
  if p = v then return new; end if;
  s := case when cardinality(old.serie) = 0 then array[v] else old.serie end || p;
  new.serie := s[greatest(cardinality(s) - 59, 1) : cardinality(s)];
  new.maximo := greatest(old.maximo, v, p);
  new.minimo := least(old.minimo, v, p);
  insert into minutos values (new.id::text, date_trunc('minute', now()), v) on conflict do nothing;
  delete from minutos where moneda = new.id::text and minuto < now() - interval '25 hours';
  select precio into new.ref24 from minutos
    where moneda = new.id::text and minuto >= now() - interval '24 hours' order by minuto limit 1;
  if new.stock <> old.stock then new.volumen := old.volumen + abs(new.plata - old.plata); end if;
  return new;
end $$;

drop trigger if exists precio_cambia on public.monedas;
create trigger precio_cambia before update of plata, stock on public.monedas
  for each row execute function public.registrar_precio();

-- Mueve el mercado (como mucho una vez cada 3 s por moneda)
create or replace function public.tick() returns void
language plpgsql security definer set search_path = public as $$
declare m record; e text; q int; c numeric; r float; p numeric;
begin
  for m in select * from monedas where movida <= now() - interval '2.9 seconds' for update skip locked loop
    e := m.mercado; q := m.quedan - 1; r := random();
    if q <= 0 then
      if e = 'crash' then e := 'recuperacion'; q := 12;
      else e := (array['alcista','bajista','estable'])[1 + floor(random() * 3)::int]; q := 10 + floor(random() * 20)::int;
      end if;
    end if;
    c := case e
      when 'alcista' then random() * 0.07 - 0.025
      when 'bajista' then random() * 0.07 - 0.045
      when 'recuperacion' then random() * 0.10 - 0.02
      else random() * 0.02 - 0.01 end;
    if r < 0.02 then e := 'subida'; q := 3; c := 0.15 + random() * 0.35;
    elsif r < 0.04 then e := 'crash'; q := 3; c := -(0.25 + random() * 0.35);
    end if;
    p := least(greatest(m.plata::numeric / m.stock * (1 + c), 0.01), 1000000000); -- nunca negativo
    update monedas set plata = p * m.stock, mercado = e, quedan = q, movida = now(),
      volumen = volumen + round((random() * 5000 * (1 + abs(c) * 20))::numeric, 2)
      where id = m.id;
  end loop;
end $$;

grant execute on function public.tick() to anon, authenticated;
