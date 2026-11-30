CREATE OR REPLACE FUNCTION public.create_store_order(p_customer_name text, p_phone text, p_address text, p_delivery_zone text, p_items jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
 v_uid uuid:=auth.uid();
 v_order_id uuid;
 v_subtotal numeric(10,2):=0;
 v_fee numeric(10,2):=0;
 v_item jsonb;
 v_product public.products%rowtype;
 v_variant public.product_variants%rowtype;
 v_qty integer;
 v_status text:='Pedido confirmado';
 v_variant_id uuid;
 v_size text;
 v_color text;
 v_store_locked boolean:=false;
begin
 if v_uid is null then raise exception 'Entre na sua conta para finalizar o pedido.'; end if;

 select coalesce(maintenance_enabled,false) into v_store_locked
 from public.store_settings where id=true;
 if coalesce(v_store_locked,false) and not public.is_store_admin() then
   raise exception 'A loja está temporariamente fechada para manutenção. Tente novamente em breve.';
 end if;

 if coalesce(trim(p_customer_name),'')='' or coalesce(trim(p_phone),'')='' or coalesce(trim(p_address),'')='' then raise exception 'Preencha nome, WhatsApp e endereço.'; end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'Sua sacola está vazia.'; end if;
 v_fee:=case p_delivery_zone when 'Samambaia Sul' then 5 when 'Samambaia Norte' then 10 when 'Riacho Fundo I' then 15 when 'Riacho Fundo II' then 18 when 'Recanto das Emas' then 15 when 'Ceilândia' then 20 when 'Taguatinga' then 15 when 'Águas Claras' then 18 when 'Vicente Pires' then 18 when 'Retirada' then 0 when 'Outro' then 0 when 'Outras regiões do DF (frete a cotar)' then 0 else null end;
 if v_fee is null then raise exception 'Selecione uma região de entrega válida.'; end if;
 if p_delivery_zone in ('Outro','Outras regiões do DF (frete a cotar)') then v_status:='Aguardando cotação do frete'; end if;

 for v_item in select * from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  if v_qty<1 or v_qty>20 then raise exception 'Quantidade inválida.'; end if;
  select * into v_product from public.products where id=(v_item->>'product_id')::uuid and active=true for update;
  if not found then raise exception 'Uma peça não está mais disponível.'; end if;
  v_variant_id:=nullif(v_item->>'variant_id','')::uuid;
  if v_variant_id is not null then
   select * into v_variant from public.product_variants where id=v_variant_id and product_id=v_product.id for update;
   if not found then raise exception 'A cor ou o tamanho escolhido não está disponível.'; end if;
   if v_variant.stock<v_qty then raise exception 'Estoque insuficiente para % / %',v_variant.color,v_variant.size; end if;
   v_size:=v_variant.size; v_color:=v_variant.color;
  else
   if exists(select 1 from public.product_variants where product_id=v_product.id) then raise exception 'Escolha cor e tamanho para: %',v_product.name; end if;
   if v_product.stock<v_qty then raise exception 'Estoque insuficiente para: %',v_product.name; end if;
   v_size:=coalesce(nullif(v_item->>'size',''),'Tamanho único'); v_color:=coalesce(nullif(v_item->>'color',''),'Única');
  end if;
  v_subtotal:=v_subtotal+v_product.price*v_qty;
 end loop;

 insert into public.orders(user_id,customer_name,customer_phone,customer_email,delivery_address,phone,address,delivery_zone,delivery_fee,subtotal,total,status,payment_status)
 values(v_uid,trim(p_customer_name),trim(p_phone),coalesce(auth.jwt()->>'email',''),trim(p_address),trim(p_phone),trim(p_address),p_delivery_zone,v_fee,v_subtotal,v_subtotal+v_fee,v_status,'Aguardando confirmação do pagamento')
 returning id into v_order_id;

 for v_item in select * from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_product from public.products where id=(v_item->>'product_id')::uuid and active=true for update;
  v_variant_id:=nullif(v_item->>'variant_id','')::uuid;
  if v_variant_id is not null then
   select * into v_variant from public.product_variants where id=v_variant_id and product_id=v_product.id for update;
   v_size:=v_variant.size; v_color:=v_variant.color;
   update public.product_variants set stock=stock-v_qty where id=v_variant.id;
  else
   v_size:=coalesce(nullif(v_item->>'size',''),'Tamanho único'); v_color:=coalesce(nullif(v_item->>'color',''),'Única');
  end if;
  insert into public.order_items(order_id,product_id,product_name,size,color,unit_price,quantity)
  values(v_order_id,v_product.id,v_product.name,v_size,v_color,v_product.price,v_qty);
  update public.products set stock=stock-v_qty where id=v_product.id;
 end loop;

 return v_order_id;
end;
$function$

