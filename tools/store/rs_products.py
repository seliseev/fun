#!/usr/bin/env python3
"""Сверка внутриигровых покупок игры с каталогом RuStore.

Какие покупки нужны игре (формат данных FUN):
  assets/targets.json  -> rustore.iapservice.products          (sku -> код товара в RuStore)
                       -> rustore.iap.non_consumable_products  (sku непотребляемых товаров)
  assets/gamedata.json -> iapservice.lots                      (цена usd_price, награда reward)
                       -> token.groups                         (что в награде: из неё название и описание)

RuStore API отдаёт каталог только на чтение (создать товар или поменять цену через API нельзя), поэтому
скрипт сверяет и печатает, что завести или исправить в RuStore Консоли (Монетизация → Товары): код, тип,
название, описание и цену. Цена в рублях - usd_price x --rub-rate, округлённая вверх до ...9 ₽
(для ориентира; в консоли можно поставить любую).

Ключу API нужен доступ к методам каталога товаров. Ключ и пакет - см. tools/store/rs_common.py в FUN.

Примеры:
  scripts/fun.sh store/rs_products                # сверка
  scripts/fun.sh store/rs_products --rub-rate 95  # пересчитать цены-ориентиры по другому курсу
"""

import argparse
import json
import math
import os
import sys

from rs_common import ROOT, RuStoreApi, get_package, load_key

TARGET = "rustore"
PRODUCT_TYPES = {"consumable": "Потребляемый", "non-consumable": "Непотребляемый"}

# Названия токенов для описаний наград
TOKEN_NAMES = {
    "gold": "монет",
    "hammer": "молотков",
    "bulb": "подсказок",
}


def load_json(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as fh:
        return json.load(fh)


def format_number(value):
    return f"{value:,}".replace(",", " ")


def describe_lot(lot, rewards):
    """Название и описание товара по его награде (русский - язык RuStore)"""
    reward = dict(rewards.get(lot["reward"], {}))
    if "noads" in reward:
        reward.pop("noads")
        bonus = ", ".join(f"{value} {TOKEN_NAMES.get(token, token)}" for token, value in reward.items())
        description = "Убирает рекламу между уровнями и баннер навсегда. Реклама за награды остаётся."
        if bonus:
            description += f" Бонус: {bonus}."
        return "Без рекламы", description
    if list(reward) == ["gold"]:
        return f"{format_number(reward['gold'])} монет", f"Набор из {format_number(reward['gold'])} монет."
    parts = ", ".join(f"{value} {TOKEN_NAMES.get(token, token)}" for token, value in reward.items())
    return lot["sku"], f"Содержит: {parts}." if parts else lot["sku"]


def rub_price(usd_price, rate):
    """Цена-ориентир в рублях: вверх до ...9"""
    value = math.ceil(usd_price * rate / 10) * 10 - 1
    return max(value, 9)


def get_required_products(rate):
    """код товара -> {sku, type, title, description, rub}"""
    targets = load_json("assets/targets.json")
    gamedata = load_json("assets/gamedata.json")
    if TARGET not in targets:
        sys.exit(f"В assets/targets.json нет блока {TARGET}")
    products = targets[TARGET]["iapservice"]["products"]
    non_consumable = set(targets[TARGET].get("iap", {}).get("non_consumable_products", []))
    lots = {lot["sku"]: lot for lot in gamedata["iapservice"]["lots"]}
    rewards = gamedata["token"]["groups"]

    required = {}
    errors = []
    for sku, product_id in products.items():
        lot = lots.get(sku)
        if not lot:
            errors.append(f"targets.json: sku {sku} нет в gamedata.json iapservice.lots")
            continue
        title, description = describe_lot(lot, rewards)
        required[product_id] = {
            "sku": sku,
            "type": "non-consumable" if sku in non_consumable or product_id in non_consumable else "consumable",
            "title": title,
            "description": description,
            "rub": rub_price(lot["usd_price"], rate),
            "usd": lot["usd_price"],
        }
    for sku in lots:
        if sku not in products:
            errors.append(f"gamedata.json: лот {sku} без кода товара в targets.json ({TARGET})")
    return required, errors


def get_price_rub(product):
    """Цена товара из каталога в рублях (tariffs[].priceValue - в копейках)"""
    for tariff in product.get("tariffs") or []:
        if tariff.get("priceValue") is not None:
            return tariff["priceValue"] / 100
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--rub-rate", type=float, default=90, help="курс для цен-ориентиров, ₽ за $ (по умолчанию 90)")
    parser.add_argument("--package", help="пакет приложения (по умолчанию - [android] package из game.project)")
    args = parser.parse_args()

    required, errors = get_required_products(args.rub_rate)
    if errors:
        sys.exit("Ошибки в данных игры:\n  " + "\n  ".join(errors))

    package = args.package or get_package()
    api = RuStoreApi(package, load_key(package))
    app_id = api.get_app_id()
    remote = {}
    for product_type in PRODUCT_TYPES:
        for product in api.list_catalog(app_id, product_type):
            remote[product["productId"]] = dict(product, productType=product.get("productType") or product_type)

    print(f"Пакет {package}, приложение {app_id}\n")
    missing = []
    problems = 0
    for product_id, info in required.items():
        product = remote.get(product_id)
        if not product:
            missing.append((product_id, info))
            print(f"  НЕТ        {product_id}")
            continue
        notes = []
        if product["productType"] != info["type"]:
            notes.append(f"тип {product['productType']}, нужен {info['type']}")
        if str(product.get("status", "active")).lower() != "active":
            notes.append(f"статус {product.get('status')}")
        price = get_price_rub(product)
        price_text = f"{price:g} ₽" if price is not None else "цена ?"
        if notes:
            problems += 1
            print(f"  ИСПРАВИТЬ  {product_id:<18} {price_text:>10}  " + "; ".join(notes))
        else:
            print(f"  есть       {product_id:<18} {price_text:>10}  {product.get('name', '')}")

    extra = sorted(set(remote) - set(required))
    for product_id in extra:
        print(f"  лишний     {product_id} (игре не нужен)")

    if missing:
        print("\nЗавести в RuStore Консоли (Монетизация → Товары):\n")
        print(f"  {'код':<18} {'тип':<15} {'цена':>8}  название / описание")
        for product_id, info in missing:
            print(f"  {product_id:<18} {PRODUCT_TYPES[info['type']]:<15} {info['rub']:>6} ₽  "
                  f"{info['title']} / {info['description']}  (в игре ${info['usd']:g})")
    if not missing and not problems:
        print("\nВсе товары на месте")
    else:
        sys.exit(1)


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        sys.exit(f"Ошибка RuStore API: {error}")
