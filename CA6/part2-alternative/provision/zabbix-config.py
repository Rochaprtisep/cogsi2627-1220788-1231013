#!/usr/bin/env python3
"""CA6 - Alternative solution: applies the Zabbix configuration kept in config/zabbix through the API.

  1. configuration.import of mediatypes.yaml and templates.yaml (native Zabbix export format)
  2. host groups, removal of the default host, autoregistration actions   (setup.yaml)
  3. user media and trigger actions (alert routing by severity)           (setup.yaml)
  4. waits for the agents to register (db, app, proxy, monitor)
  5. global dashboard                                                      (setup.yaml)
  6. validation: every host available, CA6 items with data and supported

Idempotent: objects are looked up by name and updated, or created when missing.
Environment: ZABBIX_URL, ZABBIX_PASSWORD (Admin), CONFIG_DIR, EXPECTED_HOSTS, WAIT_SECONDS.
Only the Python standard library and PyYAML (python3-yaml) are used.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request

import yaml

URL = os.environ.get("ZABBIX_URL", "http://localhost/api_jsonrpc.php")
PASSWORD = os.environ["ZABBIX_PASSWORD"]
DEFAULT_PASSWORD = "zabbix"   # password of "Admin" right after the schema import
CONFIG_DIR = os.environ.get("CONFIG_DIR", "/vagrant/config/zabbix")
EXPECTED_HOSTS = os.environ.get("EXPECTED_HOSTS", "db app proxy monitor").split()
WAIT_SECONDS = int(os.environ.get("WAIT_SECONDS", "300"))

DISCOVERED_GROUP = "Discovered hosts"
SEVERITY = {"not_classified": 0, "information": 1, "warning": 2, "average": 3, "high": 4, "disaster": 5}
ID_FIELD = {"hostgroup": "groupid", "template": "templateid", "host": "hostid", "mediatype": "mediatypeid"}
FIELD_TYPE = {"int": 0, "str": 1, "group": 2, "host": 3, "item": 4, "graph": 6}


def log(msg):
    print("[zabbix-config] " + msg, flush=True)


class ApiError(Exception):
    pass


class Zabbix:
    def __init__(self, url):
        self.url = url
        self.token = None

    def call(self, method, params=None, auth=True):
        body = {"jsonrpc": "2.0", "method": method, "params": params if params is not None else {}, "id": 1}
        headers = {"Content-Type": "application/json-rpc"}
        if auth and self.token:
            headers["Authorization"] = "Bearer " + self.token
        req = urllib.request.Request(self.url, json.dumps(body).encode(), headers)
        with urllib.request.urlopen(req, timeout=120) as resp:
            answer = json.load(resp)
        if "error" in answer:
            err = answer["error"]
            raise ApiError("%s: %s %s" % (method, err.get("message"), err.get("data")))
        return answer["result"]

    def login(self, password):
        self.token = self.call("user.login", {"username": "Admin", "password": password}, auth=False)


# ------------------------------------------------------------------ helpers
def read_text(name):
    with open(os.path.join(CONFIG_DIR, name), encoding="utf-8") as f:
        return f.read().replace("\r\n", "\n")


def by_name(api, method, names, field="name", key=None, extra=None):
    """{name: id} for the objects of <method> whose <field> is in <names>."""
    key = key or ID_FIELD[method.split(".")[0]]
    params = {"output": [key, field], "filter": {field: names}}
    params.update(extra or {})
    return {o[field]: o[key] for o in api.call(method, params)}


def need(mapping, name, kind):
    if name not in mapping:
        raise SystemExit("[zabbix-config] ERRO: %s '%s' nao existe" % (kind, name))
    return mapping[name]


def upsert_action(api, action):
    found = api.call("action.get", {"output": ["actionid"], "filter": {"name": action["name"]}})
    if found:
        update = dict(action, actionid=found[0]["actionid"])
        update.pop("eventsource")
        api.call("action.update", update)
        return "atualizada"
    api.call("action.create", action)
    return "criada"


# ------------------------------------------------------------------ 0. login (first run: change the default password)
def connect():
    api = Zabbix(URL)
    for _ in range(30):
        try:
            api.call("apiinfo.version", auth=False)
            break
        except (urllib.error.URLError, ApiError):
            time.sleep(2)
    try:
        api.login(PASSWORD)
        log("Login como Admin (password de secrets/zabbix_admin_password)")
    except ApiError:
        api.login(DEFAULT_PASSWORD)
        admin = api.call("user.get", {"output": ["userid"], "filter": {"username": "Admin"}})[0]
        api.call("user.update", {"userid": admin["userid"], "current_passwd": DEFAULT_PASSWORD, "passwd": PASSWORD})
        log("Password por omissao do Admin substituida pela de secrets/zabbix_admin_password")
        api.login(PASSWORD)
    return api


# ------------------------------------------------------------------ 1. native imports
def import_file(api, name):
    rule = {"createMissing": True, "updateExisting": True}
    rules = {
        "template_groups": rule, "host_groups": rule, "templates": rule, "valueMaps": rule,
        "templateDashboards": rule, "templateLinkage": {"createMissing": True}, "items": rule,
        "discoveryRules": rule, "triggers": rule, "graphs": rule, "httptests": rule, "mediaTypes": rule,
    }
    api.call("configuration.import", {"format": "yaml", "rules": rules, "source": read_text(name)})
    log("Importado: config/zabbix/%s" % name)


# ------------------------------------------------------------------ 2. groups, hosts, autoregistration
def apply_groups(api, setup):
    existing = by_name(api, "hostgroup.get", setup["host_groups"])
    for name in setup["host_groups"]:
        if name not in existing:
            api.call("hostgroup.create", {"name": name})
            log("Grupo de hosts criado: %s" % name)


def remove_default_hosts(api, setup):
    hosts = by_name(api, "host.get", setup.get("remove_hosts", []), field="host")
    if hosts:
        api.call("host.delete", list(hosts.values()))
        log("Removido(s) host(s) por omissao: %s" % ", ".join(hosts))


def apply_autoregistration(api, setup):
    rules = setup["autoregistration"]
    groups = by_name(api, "hostgroup.get", sorted({g for r in rules for g in r["groups"]} | {DISCOVERED_GROUP}))
    templates = by_name(api, "template.get", sorted({t for r in rules for t in r["templates"]}), field="host")
    for rule in rules:
        action = {
            "name": rule["name"],
            "eventsource": 2,   # autoregistration
            "status": 0,
            "filter": {"evaltype": 0, "conditions": [
                {"conditiontype": 24, "operator": 2, "value": rule["metadata"]},   # host metadata contains
            ]},
            "operations": [
                {"operationtype": 2},                                              # add host
                {"operationtype": 4, "opgroup": [{"groupid": need(groups, g, "grupo")} for g in rule["groups"]]},
                {"operationtype": 6, "optemplate": [{"templateid": need(templates, t, "template")} for t in rule["templates"]]},
                # "add host" also puts the host in the default group for new hosts: take it out
                {"operationtype": 5, "opgroup": [{"groupid": need(groups, DISCOVERED_GROUP, "grupo")}]},
            ],
        }
        log("Autoregistration '%s' %s" % (rule["name"], upsert_action(api, action)))


# ------------------------------------------------------------------ 3. alert routing
def severity_mask(names):
    return sum(1 << SEVERITY[n] for n in names)


def apply_notifications(api, setup):
    cfg = setup["notifications"]
    user = api.call("user.get", {"output": ["userid"], "filter": {"username": cfg["user"]}})[0]
    mediatypes = by_name(api, "mediatype.get", sorted({m["mediatype"] for m in cfg["media"]}))
    medias = [{
        "mediatypeid": need(mediatypes, m["mediatype"], "media type"),
        "sendto": m["sendto"],
        "active": 0,
        "severity": severity_mask(m["severities"]),
        "period": "1-7,00:00-24:00",
    } for m in cfg["media"]]
    api.call("user.update", {"userid": user["userid"], "medias": medias})
    log("Media do utilizador %s: %s" % (cfg["user"], ", ".join(
        "%s (%s)" % (m["sendto"], "/".join(m["severities"])) for m in cfg["media"])))

    for spec in setup["trigger_actions"]:
        group = need(by_name(api, "hostgroup.get", [spec["host_group"]]), spec["host_group"], "grupo")
        conditions = [
            {"conditiontype": 0, "operator": 0, "value": group},                                   # host group =
            {"conditiontype": 4, "operator": 5, "value": str(SEVERITY[spec["severity_from"]])},    # severity >=
        ]
        if "severity_to" in spec:
            conditions.append({"conditiontype": 4, "operator": 6, "value": str(SEVERITY[spec["severity_to"]])})  # <=
        notify = spec["notify"]
        nuser = api.call("user.get", {"output": ["userid"], "filter": {"username": notify["user"]}})[0]
        action = {
            "name": spec["name"],
            "eventsource": 0,   # triggers
            "status": 0,
            "esc_period": spec["esc_period"],
            "pause_suppressed": 1,
            "notify_if_canceled": 1,
            "filter": {"evaltype": 1, "conditions": conditions},   # AND
            "operations": [{
                "operationtype": 0,   # send message
                "esc_step_from": notify["step_from"],
                "esc_step_to": notify["step_to"],
                "esc_period": notify.get("esc_period", "0"),
                "opmessage": {"default_msg": 1, "mediatypeid": need(mediatypes, notify["mediatype"], "media type")},
                "opmessage_usr": [{"userid": nuser["userid"]}],
            }],
            "recovery_operations": [{"operationtype": 11, "opmessage": {"default_msg": 1}}] if spec.get("recovery") else [],
        }
        log("Rota '%s' %s" % (spec["name"], upsert_action(api, action)))


# ------------------------------------------------------------------ 4. wait for the agents
def wait_for_hosts(api):
    log("A aguardar o registo dos agentes: %s (ate %ds)" % (", ".join(EXPECTED_HOSTS), WAIT_SECONDS))
    deadline = time.time() + WAIT_SECONDS
    while True:
        hosts = api.call("host.get", {"output": ["host", "active_available"], "filter": {"host": EXPECTED_HOSTS},
                                      "selectParentTemplates": ["host"]})
        ready = {h["host"] for h in hosts if h["parentTemplates"]}
        if ready >= set(EXPECTED_HOSTS):
            log("Hosts registados: %s" % ", ".join(sorted(ready)))
            return True
        if time.time() > deadline:
            log("AVISO: hosts por registar: %s" % ", ".join(sorted(set(EXPECTED_HOSTS) - ready)))
            return False
        time.sleep(5)


# ------------------------------------------------------------------ 5. dashboard
def widget_fields(api, spec, cache):
    fields = []

    def emit(name, value):
        if isinstance(value, bool) or isinstance(value, int):
            fields.append({"type": FIELD_TYPE["int"], "name": name, "value": int(value)})
        elif isinstance(value, str):
            fields.append({"type": FIELD_TYPE["str"], "name": name, "value": value})
        elif isinstance(value, dict) and "group" in value:
            groups = cache.setdefault("group", {})
            if value["group"] not in groups:
                groups.update(by_name(api, "hostgroup.get", [value["group"]]))
            fields.append({"type": FIELD_TYPE["group"], "name": name, "value": need(groups, value["group"], "grupo")})
        elif isinstance(value, dict) and "item" in value:
            host, key = value["item"]
            if (host, key) not in cache:
                found = api.call("item.get", {"output": ["itemid"], "host": host, "filter": {"key_": key}})
                if not found:
                    raise SystemExit("[zabbix-config] ERRO: item %s:%s nao existe" % (host, key))
                cache[(host, key)] = found[0]["itemid"]
            fields.append({"type": FIELD_TYPE["item"], "name": name, "value": cache[(host, key)]})
        elif isinstance(value, dict) and "graph" in value:
            host, gname = value["graph"]
            hostid = need(by_name(api, "host.get", [host], field="host"), host, "host")
            found = api.call("graph.get", {"output": ["graphid"], "hostids": [hostid], "filter": {"name": gname}})
            if not found:
                raise SystemExit("[zabbix-config] ERRO: grafico %s:%s nao existe" % (host, gname))
            fields.append({"type": FIELD_TYPE["graph"], "name": name, "value": found[0]["graphid"]})
        else:
            raise SystemExit("[zabbix-config] ERRO: valor de campo nao suportado em %s: %r" % (name, value))

    for name, value in spec.items():
        if isinstance(value, list):
            for i, v in enumerate(value):
                emit("%s.%d" % (name, i), v)
        else:
            emit(name, value)
    return fields


def apply_dashboard(api, setup):
    spec = setup["dashboard"]
    cache = {}
    pages = []
    for page in spec["pages"]:
        widgets = []
        for w in page["widgets"]:
            widgets.append({
                "type": w["type"], "name": w["name"], "x": w["x"], "y": w["y"],
                "width": w["width"], "height": w["height"], "view_mode": 0,
                "fields": widget_fields(api, w.get("fields", {}), cache),
            })
        pages.append({"name": page["name"], "display_period": 0, "widgets": widgets})
    dashboard = {"name": spec["name"], "display_period": spec.get("display_period", 30),
                 "auto_start": spec.get("auto_start", 1), "private": 0, "pages": pages}
    found = api.call("dashboard.get", {"output": ["dashboardid"], "filter": {"name": spec["name"]}})
    if found:
        api.call("dashboard.update", dict(dashboard, dashboardid=found[0]["dashboardid"]))
        log("Dashboard '%s' atualizado (%d paginas)" % (spec["name"], len(pages)))
    else:
        api.call("dashboard.create", dashboard)
        log("Dashboard '%s' criado (%d paginas)" % (spec["name"], len(pages)))


# ------------------------------------------------------------------ 6. validation
def validate(api):
    """Like monitor.sh in Part 2: summary per host, fails if a host or a CA6 item is not working."""
    groups = by_name(api, "hostgroup.get", ["CA6"])
    hosts = api.call("host.get", {"output": ["hostid", "host", "active_available"], "groupids": list(groups.values()),
                                  "selectHostGroups": ["name"], "selectParentTemplates": ["host"]})
    ok = True
    log("Resumo:")
    print("  %-8s %-11s %-20s %s" % ("HOST", "AGENTE", "GRUPOS", "TEMPLATES"))
    for h in sorted(hosts, key=lambda h: h["host"]):
        avail = {"0": "desconhecido", "1": "UP", "2": "DOWN"}.get(h["active_available"], "?")
        ok &= avail == "UP"
        print("  %-8s %-11s %-20s %s" % (h["host"], avail,
              ",".join(sorted(g["name"] for g in h["hostgroups"])),
              ", ".join(sorted(t["host"] for t in h["parentTemplates"]))))
    # only the CA6 items (the official "Zabbix server health" template also has items for processes
    # that are not started in this installation, which are reported as not supported on purpose)
    ca6_templates = api.call("template.get", {"output": ["templateid"], "search": {"host": "CA6 "}, "startSearch": True})
    ca6_keys = {i["key_"] for i in api.call("item.get", {"output": ["key_"], "templated": True,
                "templateids": [t["templateid"] for t in ca6_templates], "webitems": True})}
    items = api.call("item.get", {"output": ["name", "key_", "state", "error", "lastclock", "flags"],
                                  "groupids": list(groups.values()), "selectHosts": ["host"],
                                  "templated": False, "webitems": True, "filter": {"status": 0}})
    items = [i for i in items if i["key_"] in ca6_keys or i["flags"] == "4" or i["key_"].startswith("web.test")]
    unsupported = [i for i in items if i["state"] == "1"]
    no_data = [i for i in items if i["state"] == "0" and i["lastclock"] == "0" and i["key_"] != "bookstore.metrics.raw"]
    log("Itens CA6: %d ativos, %d ainda sem dados, %d nao suportados" % (len(items), len(no_data), len(unsupported)))
    for i in unsupported:
        print("  NAO SUPORTADO %s:%s -> %s" % (i["hosts"][0]["host"], i["key_"], i["error"][:150]))
    for i in no_data:
        print("  sem dados    %s:%s" % (i["hosts"][0]["host"], i["key_"]))
    problems = api.call("problem.get", {"output": ["name", "severity"], "groupids": list(groups.values()), "recent": False})
    log("Problemas ativos: %d%s" % (len(problems), "".join("\n  - " + p["name"] for p in problems)))
    return ok and not unsupported


def main():
    with open(os.path.join(CONFIG_DIR, "setup.yaml"), encoding="utf-8") as f:
        setup = yaml.safe_load(f)
    api = connect()
    import_file(api, "mediatypes.yaml")
    import_file(api, "templates.yaml")
    apply_groups(api, setup)
    remove_default_hosts(api, setup)
    apply_autoregistration(api, setup)
    apply_notifications(api, setup)
    registered = wait_for_hosts(api)
    if registered:
        apply_dashboard(api, setup)
    else:
        log("Dashboard nao aplicado (faltam hosts): corre 'vagrant provision monitor --provision-with zabbix-config' mais tarde")
    # items need a few collection cycles after the templates are linked
    deadline = time.time() + (90 if registered else 0)
    while True:
        healthy = validate(api)
        if healthy or time.time() > deadline:
            break
        log("A aguardar pela primeira recolha de todos os itens...")
        time.sleep(20)
    if not (registered and healthy):
        log("Ha hosts ou itens que nao estao OK (ver acima)")
        sys.exit(1)
    log("Configuracao aplicada e validada.")


if __name__ == "__main__":
    main()
