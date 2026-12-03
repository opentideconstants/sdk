/* Station, set, constituent and validation accessors.
 * A station owns its parsed line; every pointer handed out is borrowed from it. */
#include "otc_internal.h"

/* --------------------------------------------------------------- building */

void otc__fill_validation(otc_validation_t *v, const cJSON *row)
{
    const cJSON *prev = otc__jget(row, "previous_release");
    memset(v, 0, sizeof *v);
    v->struct_size = sizeof *v;
    v->set_id = otc__jstr(row, "set_id");
    v->reference_source = otc__jstr(row, "reference_source");
    v->reference_station = otc__jstr(row, "reference_station");
    v->reference_distance_km = otc__jnum(row, "reference_distance_km");
    v->window = otc__jstr(row, "window");
    v->time_mae_min = otc__jnum(row, "time_mae_min");
    v->time_p95_min = otc__jnum(row, "time_p95_min");
    v->time_bias_min = otc__jnum(row, "time_bias_min");
    v->height_mae_m = otc__jnum(row, "height_mae_m");
    v->range_error_m = otc__jnum(row, "range_error_m");
    v->missed_events = otc__jint(row, "missed_events");
    v->extra_events = otc__jint(row, "extra_events");
    /* without previous_release its numbers read as missing (NaN, -1), not as zeros */
    v->previous_release.time_mae_min = v->previous_release.time_p95_min = v->previous_release.time_bias_min = NAN;
    v->previous_release.height_mae_m = v->previous_release.range_error_m = NAN;
    v->previous_release.missed_events = v->previous_release.extra_events = -1;
    if (cJSON_IsObject(prev)) {
        v->has_previous_release = true;
        v->previous_release.time_mae_min = otc__jnum(prev, "time_mae_min");
        v->previous_release.time_p95_min = otc__jnum(prev, "time_p95_min");
        v->previous_release.time_bias_min = otc__jnum(prev, "time_bias_min");
        v->previous_release.height_mae_m = otc__jnum(prev, "height_mae_m");
        v->previous_release.range_error_m = otc__jnum(prev, "range_error_m");
        v->previous_release.missed_events = otc__jint(prev, "missed_events");
        v->previous_release.extra_events = otc__jint(prev, "extra_events");
    }
}

/* A string of the parsed line (borrowed from the station), or "" when absent. */
static const char *borrowed(const cJSON *j, const char *key)
{
    const char *v = otc__jstr(j, key);
    return v ? v : "";
}

void otc__fill_constituent(otc_constituent_t *c, const cJSON *j)
{
    memset(c, 0, sizeof *c);
    c->struct_size = sizeof *c;
    c->name = borrowed(j, "name");
    c->source_name = borrowed(j, "source_name");
    c->doodson = borrowed(j, "doodson");
    c->kept_reason = borrowed(j, "kept_reason");
    c->speed_deg_per_hour = otc__jnum(j, "speed_deg_per_hour");
    c->amplitude_m = otc__jnum(j, "amplitude_m");
    c->phase_deg = otc__jnum(j, "phase_deg");
    c->amp_uncertainty_m = otc__jnum(j, "amp_uncertainty_m");
    c->phase_uncertainty_deg = otc__jnum(j, "phase_uncertainty_deg");
}

static int set_ptr_cmp(const void *a, const void *b)
{
    const otc_set *x = *(otc_set *const *)a, *y = *(otc_set *const *)b;
    const cJSON *p = otc__jstr_item(x->json, "set_id"), *q = otc__jstr_item(y->json, "set_id");
    if (x->recommended != y->recommended) return x->recommended ? -1 : 1;
    if (!p || !q) return p ? 1 : (q ? -1 : 0);
    return otc__bytes_cmp(p->valuestring, otc__jstr_len(p), q->valuestring, otc__jstr_len(q));   /* in full */
}

/* by window, stable (ties keep file order) */
static void sort_by_window(const otc_validation_t **v, size_t n)
{
    size_t i, j;
    for (i = 1; i < n; i++) {
        const otc_validation_t *x = v[i];
        j = i;
        while (j > 0 && otc__strcmp_null(v[j - 1]->window, x->window) > 0) {
            v[j] = v[j - 1];
            j--;
        }
        v[j] = x;
    }
}

static void free_sets(otc_station_t *st)
{
    size_t i;
    if (!st->sets) return;   /* the calloc failed: there is nothing in it to free */
    for (i = 0; i < st->n_sets; i++) {
        free(st->sets[i].cons);
        free((void *)st->sets[i].val);
        free(st->sets[i].flags);
        free(st->sets[i].drops);
        free(st->sets[i].tb.ev);
    }
    free(st->sets);
}

void otc_station_free(otc_station_t *st)
{
    if (!st) return;
    free(st->source_records);
    free(st->offset_flags);
    free_sets(st);
    free(st->order_all);
    free(st->order_usable);
    free(st->val);
    free(st->redirected_from);
    cJSON_Delete(st->root);
    free(st);
}

static otc_status build_set(const otc_release *rel, size_t n_val, otc_validation_t *validation, otc_station_t *parent, otc_set *s, const cJSON *j, const cJSON *rec_id, const cJSON *vals)
{
    const cJSON *cons = otc__jget(j, "constituents"), *flags = otc__jget(j, "qc_flags");
    const cJSON *drops = otc__jget(j, "dropped_constituents"), *x;
    const cJSON *set_id = otc__jstr_item(j, "set_id");
    size_t i;
    s->json = j;
    s->fallback.json = otc__jget(j, "fallback");
    s->station = parent;
    s->conv = otc__find_convention(rel, otc__jstr(j, "convention_id"));
    s->lic = otc__find_licence(rel, otc__jstr(j, "licence_id"));
    s->recommended = otc__jstr_same(rec_id, set_id);   /* in full: a NUL inside never matches less */
    s->no_constants = otc__parse_qc_status(otc__jstr(j, "qc_status")) == OTC_QC_STATUS_NO_CONSTANTS;
    s->n_cons = cJSON_IsArray(cons) ? (size_t)cJSON_GetArraySize(cons) : 0;
    s->cons = (otc_constituent_t *)calloc(s->n_cons ? s->n_cons : 1, sizeof *s->cons);
    if (!s->cons) return OTC_E_NOMEM;
    i = 0;
    if (cJSON_IsArray(cons)) cJSON_ArrayForEach(x, cons) otc__fill_constituent(&s->cons[i++], x);
    s->n_flags = cJSON_IsArray(flags) ? (size_t)cJSON_GetArraySize(flags) : 0;
    s->flags = (otc_qc_flag *)calloc(s->n_flags ? s->n_flags : 1, sizeof *s->flags);
    if (!s->flags) return OTC_E_NOMEM;
    i = 0;
    if (cJSON_IsArray(flags)) cJSON_ArrayForEach(x, flags) s->flags[i++].json = x;
    s->n_drops = cJSON_IsArray(drops) ? (size_t)cJSON_GetArraySize(drops) : 0;
    s->drops = (otc_dropped *)calloc(s->n_drops ? s->n_drops : 1, sizeof *s->drops);
    if (!s->drops) return OTC_E_NOMEM;
    i = 0;
    if (cJSON_IsArray(drops)) cJSON_ArrayForEach(x, drops) s->drops[i++].json = x;
    s->span.json = otc__jget(j, "record_span");
    s->has_span = cJSON_IsObject(s->span.json);
    s->datum.json = otc__jget(j, "datum");
    s->has_datum = cJSON_IsObject(s->datum.json);
    s->tb.json = otc__jget(j, "time_base");
    s->has_tb = cJSON_IsObject(s->tb.json);
    if (s->has_tb) {
        const cJSON *ev = otc__jget(s->tb.json, "evidence");
        s->tb.n_ev = cJSON_IsArray(ev) ? (size_t)cJSON_GetArraySize(ev) : 0;
        s->tb.ev = (otc_time_base_evidence *)calloc(s->tb.n_ev ? s->tb.n_ev : 1, sizeof *s->tb.ev);
        if (!s->tb.ev) return OTC_E_NOMEM;
        i = 0;
        if (cJSON_IsArray(ev)) cJSON_ArrayForEach(x, ev) s->tb.ev[i++].json = x;
    }
    s->build.json = otc__jget(otc__jget(j, "provenance"), "build");
    s->has_build = cJSON_IsObject(s->build.json);
    /* the station's validation rows for this set, by window */
    s->val = (const otc_validation_t **)calloc(n_val ? n_val : 1, sizeof *s->val);
    if (!s->val) return OTC_E_NOMEM;
    i = 0;
    if (cJSON_IsArray(vals)) {
        cJSON_ArrayForEach(x, vals) {   /* validation[i] is the i-th row */
            if (otc__jstr_same(otc__jstr_item(x, "set_id"), set_id)) s->val[s->n_val++] = &validation[i];
            i++;
        }
    }
    sort_by_window(s->val, s->n_val);
    return OTC_OK;
}

static void bind_station_fields(otc_station_t *station, const otc__prepared_station_fields *prepared)
{
    station->source_records = prepared->source_records;
    station->n_source_records = prepared->n_source_records;
    station->offset_flags = prepared->offset_flags;
    station->n_offset_flags = prepared->n_offset_flags;
    station->offset_fallback = prepared->offset_fallback;
    station->offset_vintage = prepared->offset_vintage;
    station->offset_provenance = prepared->offset_provenance;
    station->root = prepared->root;
    station->rel = prepared->rel;
    station->kind = prepared->kind;
    station->sets = prepared->sets;
    station->n_sets = prepared->n_sets;
    station->order_all = prepared->order_all;
    station->n_all = prepared->n_all;
    station->order_usable = prepared->order_usable;
    station->n_usable = prepared->n_usable;
    station->rec = prepared->rec;
    station->val = prepared->val;
    station->n_val = prepared->n_val;
}

void otc__station_prepared_clear(otc__prepared_station_fields *prepared)
{
    if (!prepared) return;
    if (prepared->destination) {
        bind_station_fields(prepared->destination, prepared);
        otc_station_free(prepared->destination);
    }
    memset(prepared, 0, sizeof *prepared);
}

otc_status otc__station_bind_prepared_fields(otc__prepared_station_fields *prepared, otc_station_t **out)
{
    otc_station_t *station;
    if (!prepared || !out || !prepared->complete || !prepared->destination || !prepared->root) return OTC_E_INVALID_ARGUMENT;
    station = prepared->destination;
    bind_station_fields(station, prepared);
    memset(prepared, 0, sizeof *prepared);
    *out = station;
    return OTC_OK;
}

otc_status otc__station_prepare_fields(const otc_release *rel, cJSON *root, otc_kind kind, long eff_pos, otc__prepared_station_fields *prepared)
{
    otc_station_t *destination = (otc_station_t *)calloc(1, sizeof *destination);
    const cJSON *sets = otc__jget(root, "constant_sets"), *vals = otc__jget(root, "validation"), *x;
    const cJSON *rec_id = otc__jstr_item(root, "recommended_set_id");
    size_t i;
    otc_status rc = OTC_OK;
    memset(prepared, 0, sizeof *prepared);
    prepared->destination = destination;
    if (!prepared->destination) { cJSON_Delete(root); return OTC_E_NOMEM; }
    prepared->root = root;
    prepared->rel = rel;
    prepared->kind = kind;
    {
        const cJSON *records = otc__jget(root, "source_records"), *record;
        const cJSON *off = otc__jget(root, "subordinate_offsets"), *flags = otc__jget(off, "qc_flags");
        prepared->n_source_records = cJSON_IsArray(records) ? (size_t)cJSON_GetArraySize(records) : 0;
        prepared->source_records = (otc_source_record *)calloc(prepared->n_source_records ? prepared->n_source_records : 1, sizeof *prepared->source_records);
        prepared->n_offset_flags = cJSON_IsArray(flags) ? (size_t)cJSON_GetArraySize(flags) : 0;
        prepared->offset_flags = (otc_qc_flag *)calloc(prepared->n_offset_flags ? prepared->n_offset_flags : 1, sizeof *prepared->offset_flags);
        if (!prepared->source_records || !prepared->offset_flags) { return OTC_E_NOMEM; }
        i = 0;
        cJSON_ArrayForEach(record, records) { prepared->source_records[i].json = record; prepared->source_records[i++].rel = rel; }
        i = 0;
        cJSON_ArrayForEach(record, flags) prepared->offset_flags[i++].json = record;
        prepared->offset_fallback.json = otc__jget(off, "fallback");
        prepared->offset_vintage.json = otc__jget(off, "vintage");
        prepared->offset_provenance.json = otc__jget(off, "provenance");
    }

    prepared->n_val = cJSON_IsArray(vals) ? (size_t)cJSON_GetArraySize(vals) : 0;
    prepared->val = (otc_validation_t *)calloc(prepared->n_val ? prepared->n_val : 1, sizeof *prepared->val);
    prepared->n_sets = cJSON_IsArray(sets) ? (size_t)cJSON_GetArraySize(sets) : 0;
    prepared->sets = (otc_set *)calloc(prepared->n_sets ? prepared->n_sets : 1, sizeof *prepared->sets);
    prepared->order_all = (otc_set **)calloc(prepared->n_sets ? prepared->n_sets : 1, sizeof *prepared->order_all);
    prepared->order_usable = (otc_set **)calloc(prepared->n_sets ? prepared->n_sets : 1, sizeof *prepared->order_usable);
    if (!prepared->val || !prepared->sets || !prepared->order_all || !prepared->order_usable) { return OTC_E_NOMEM; }
    i = 0;
    if (cJSON_IsArray(vals)) cJSON_ArrayForEach(x, vals) otc__fill_validation(&prepared->val[i++], x);
    i = 0;
    if (cJSON_IsArray(sets)) {
        cJSON_ArrayForEach(x, sets) {
            if ((rc = build_set(rel, prepared->n_val, prepared->val, prepared->destination, &prepared->sets[i], x, rec_id, vals)) != OTC_OK) break;
            /* under commercial_only the recommended set is the effective one */
            if (eff_pos != OTC__REC_FROM_LINE) prepared->sets[i].recommended = (long)i == eff_pos;
            if (prepared->sets[i].recommended) prepared->rec = &prepared->sets[i];
            prepared->order_all[i] = &prepared->sets[i];
            i++;
        }
    }
    if (rc != OTC_OK) {
        prepared->n_sets = i + 1;
        return rc;
    }
    prepared->n_all = prepared->n_sets;
    if (prepared->n_all > 1) qsort(prepared->order_all, prepared->n_all, sizeof *prepared->order_all, set_ptr_cmp);
    for (i = 0; i < prepared->n_all; i++)
        if (!prepared->order_all[i]->no_constants) prepared->order_usable[prepared->n_usable++] = prepared->order_all[i];
    prepared->complete = true;
    return OTC_OK;
}

otc_status otc__station_build(const otc_release *rel, cJSON *root, otc_kind kind, long eff_pos, otc_station_t **out)
{
    otc__prepared_station_fields prepared;
    otc_status status;
    *out = NULL;
    status = otc__station_prepare_fields(rel, root, kind, eff_pos, &prepared);
    if (status == OTC_OK) status = otc__station_bind_prepared_fields(&prepared, out);
    if (status != OTC_OK) otc__station_prepared_clear(&prepared);
    return status;
}

/* --------------------------------------------------------- station fields */

#define ST_STR(NAME, KEY)                                                                      \
    otc_status NAME(const otc_station_t *st, char *buf, size_t len, size_t *needed)            \
    {                                                                                          \
        return st ? otc__copy_member(st->root, KEY, buf, len, needed) : OTC_E_INVALID_ARGUMENT; \
    }
ST_STR(otc_station_station_id, "station_id")
ST_STR(otc_station_name, "name")
ST_STR(otc_station_country, "country")
ST_STR(otc_station_timezone, "timezone")

otc_status otc_station_redirected_from(const otc_station_t *st, char *buf, size_t len, size_t *needed)
{
    return st ? otc__copy_str(st->redirected_from, buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}

double otc_station_lat(const otc_station_t *st) { return st ? otc__jnum(st->root, "lat") : NAN; }
double otc_station_lon(const otc_station_t *st) { return st ? otc__jnum(st->root, "lon") : NAN; }

otc_station_type_t otc_station_type(const otc_station_t *st)
{
    return st ? otc__parse_station_type(otc__jstr(st->root, "type")) : OTC_STATION_TYPE_UNSET;
}

otc_kind otc_station_kind(const otc_station_t *st) { return st ? st->kind : OTC_KIND_UNSET; }

otc_station_status_t otc_station_status(const otc_station_t *st)
{
    if (!st) return OTC_STATION_STATUS_UNSET;
    /* a line with no status (or null) is an active station */
    return otc__jget(st->root, "status") ? otc__parse_station_status(otc__jstr(st->root, "status")) : OTC_STATION_STATUS_ACTIVE;
}

bool otc_station_is_reference(const otc_station_t *st) { return otc_station_type(st) == OTC_STATION_TYPE_REFERENCE; }
bool otc_station_is_subordinate(const otc_station_t *st)
{
    return otc_station_type(st) == OTC_STATION_TYPE_SUBORDINATE;
}
bool otc_station_is_tide(const otc_station_t *st) { return otc_station_kind(st) == OTC_KIND_TIDE; }
bool otc_station_is_current(const otc_station_t *st) { return otc_station_kind(st) == OTC_KIND_CURRENT; }

static const cJSON *aliases_of(const otc_station_t *st)
{
    const cJSON *a = st ? otc__jget(st->root, "aliases") : NULL;
    return cJSON_IsObject(a) ? a : NULL;
}

size_t otc_station_alias_system_count(const otc_station_t *st)
{
    const cJSON *a = aliases_of(st);
    return a ? (size_t)cJSON_GetArraySize(a) : 0;
}

otc_status otc_station_alias_system_at(const otc_station_t *st, size_t i, char *buf, size_t len, size_t *needed)
{
    const cJSON *a = aliases_of(st);
    if (!a || i >= (size_t)cJSON_GetArraySize(a)) return OTC_E_INVALID_ARGUMENT;
    return otc__copy_str(cJSON_GetArrayItem(a, (int)i)->string, buf, len, needed);
}

size_t otc_station_alias_count(const otc_station_t *st, const char *system)
{
    const cJSON *v = system ? otc__jget(aliases_of(st), system) : NULL;
    if (cJSON_IsString(v)) return 1;
    return cJSON_IsArray(v) ? (size_t)cJSON_GetArraySize(v) : 0;
}

otc_status otc_station_alias_at(const otc_station_t *st, const char *system, size_t i, char *buf, size_t len,
                                size_t *needed)
{
    const cJSON *v = system ? otc__jget(aliases_of(st), system) : NULL;
    if (cJSON_IsString(v) && i == 0) return otc__copy_jstr(v, buf, len, needed);
    if (cJSON_IsArray(v) && i < (size_t)cJSON_GetArraySize(v)) {
        const cJSON *x = cJSON_GetArrayItem(v, (int)i);
        if (cJSON_IsString(x)) return otc__copy_jstr(x, buf, len, needed);
    }
    return OTC_E_INVALID_ARGUMENT;
}

otc_status otc_station_raw_json(const otc_station_t *st, char *buf, size_t len, size_t *needed)
{
    return st ? otc__copy_json(st->root, buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}

/* Additive source discovery. All copies use the JSON helpers so embedded NULs
 * in retained strings survive the caller-buffer projection. */
static int discovery_add(cJSON *object, const char *key, cJSON *value)
{
    if (!value) return 0;
    if (!cJSON_AddItemToObject(object, key, value)) { cJSON_Delete(value); return 0; }
    return 1;
}

static int discovery_copy(cJSON *object, const char *key, const cJSON *value)
{
    return discovery_add(object, key, value ? otc__json_dup(value) : cJSON_CreateNull());
}

static int discovery_string(cJSON *object, const char *key, const char *value)
{
    return discovery_add(object, key, value ? cJSON_CreateString(value) : cJSON_CreateNull());
}

static int discovery_append(cJSON *array, cJSON *value)
{
    if (!value) return 0;
    if (!cJSON_AddItemToArray(array, value)) { cJSON_Delete(value); return 0; }
    return 1;
}

static int discovery_same_optional(const cJSON *a, const cJSON *b, const char *key)
{
    const cJSON *x = otc__jget(a, key), *y = otc__jget(b, key);
    return (!x && !y) || (x && y && cJSON_Compare(x, y, 1));
}

static const cJSON *discovery_source(const otc_station_t *station, const cJSON *owner)
{
    const cJSON *source, *found = NULL;
    cJSON_ArrayForEach(source, otc__jget(station->root, "source_records")) {
        const cJSON *name = otc__jstr_item(source, "source"), *set_source = otc__jstr_item(owner, "source");
        const cJSON *id;
        int member = 0, source_matches = otc__jstr_is(name, "gesla") ? otc__jstr_is(set_source, "gesla-fit") :
            otc__jstr_is(name, "ticon") ? otc__jstr_is(set_source, "ticon-4") : otc__jstr_same(name, set_source);
        if (!source_matches ||
            !discovery_same_optional(source, owner, "source_record_id") ||
            !discovery_same_optional(source, owner, "source_version") ||
            !discovery_same_optional(source, owner, "source_model")) continue;
        cJSON_ArrayForEach(id, otc__jget(source, "published_set_ids"))
            if (otc__jstr_same(id, otc__jstr_item(owner, "set_id"))) member = 1;
        if (!member) continue;
        if (found) return NULL;
        found = source;
    }
    return found;
}

static int discovery_declaration(cJSON *array, const cJSON *source, const cJSON *attribution, const char *scope,
                                 const cJSON *set_id, const char *path, const cJSON *candidate)
{
    static const char *keys[] = {"source", "source_record_id", "source_version", "licence_id", "upstream_licence_id"};
    size_t i;
    cJSON *entry = cJSON_CreateObject();
    const cJSON *published = otc__jget(attribution, "published_set_ids"), *provenance = otc__jget(source, "provenance");
    if (!provenance) provenance = otc__jget(attribution, "provenance");
    if (!entry) return 0;
    if (!discovery_string(entry, "scope", scope) || !discovery_copy(entry, "set_id", set_id) ||
        !discovery_string(entry, "field_path", path) || !discovery_copy(entry, "candidate", candidate) ||
        !discovery_copy(entry, "disposition", otc__jget(attribution, "disposition")) || !discovery_copy(entry, "provenance", provenance) ||
        !discovery_add(entry, "published_set_ids", cJSON_IsArray(published) ? otc__json_dup(published) : cJSON_CreateArray())) goto failed;
    for (i = 0; i < sizeof keys / sizeof keys[0]; i++)
        if (!discovery_copy(entry, keys[i], otc__jget(source, keys[i]))) goto failed;
    return discovery_append(array, entry);
failed:
    cJSON_Delete(entry); return 0;
}

static const cJSON *discovery_candidate_set(const otc_station_t *station, const cJSON *source, const cJSON *candidate)
{
    size_t i;
    const cJSON *id = otc__jstr_item(candidate, "set_id"), *record = otc__jget(candidate, "source_record_id");
    const cJSON *bound = otc__jget(otc__jget(candidate, "input_binding"), "set_id");
    if (!id || !otc__jstr_len(id) || (record && !cJSON_Compare(record, otc__jget(source, "source_record_id"), 1)) ||
        (bound && !cJSON_Compare(bound, id, 1))) return NULL;
    for (i = 0; i < station->n_sets; i++)
        if (otc__jstr_same(id, otc__jstr_item(station->sets[i].json, "set_id")) && discovery_source(station, station->sets[i].json) == source) return id;
    return NULL;
}

static int discovery_metadata_value(cJSON *array, const cJSON *source, const cJSON *value, const char *path)
{
    return !value || cJSON_IsNull(value) || discovery_declaration(array, source, source, "station", NULL, path, value);
}

/* The eight recognized source metadata paths are intentionally explicit. */
static int discovery_metadata(cJSON *array, const cJSON *source, size_t index)
{
    const cJSON *metadata = otc__jget(source, "original_metadata"), *value, *models, *model;
    const char *numeric[] = {"datum_elevation_cm", "msl_above_datum_cm", "msl_elevation_cm"};
    char base[128], path[512];
    cJSON *decoded = NULL;
    size_t i;
    int pass, model_index;
    snprintf(base, sizeof base, "$[\"source_records\"][%zu][\"original_metadata\"]", index);
    snprintf(path, sizeof path, "%s[\"DATUM INFORMATION\"]", base);
    if (!discovery_metadata_value(array, source, otc__jget(metadata, "DATUM INFORMATION"), path)) return 0;
    snprintf(path, sizeof path, "%s[\"source_header\"][\"DATUM INFORMATION\"]", base);
    if (!discovery_metadata_value(array, source, otc__jget(otc__jget(metadata, "source_header"), "DATUM INFORMATION"), path)) return 0;
    value = otc__jget(metadata, "original_row_json");
    if (cJSON_IsString(value)) {
        if (otc__json_parse_st(value->valuestring, otc__jstr_len(value), &decoded) == OTC_E_NOMEM) return 0;
        value = decoded;
    }
    snprintf(path, sizeof path, "%s[\"original_row_json\"]%s[\"DATUM INFORMATION\"]", base, decoded ? "::json" : "");
    if (cJSON_IsObject(value) && !discovery_metadata_value(array, source, otc__jget(value, "DATUM INFORMATION"), path)) { cJSON_Delete(decoded); return 0; }
    cJSON_Delete(decoded); decoded = NULL;
    value = otc__jget(otc__jget(metadata, "source_parsed_harmonics"), "station");
    for (i = 0; i < sizeof numeric / sizeof numeric[0]; i++) {
        snprintf(path, sizeof path, "%s[\"source_parsed_harmonics\"][\"station\"][\"%s\"]", base, numeric[i]);
        if (!discovery_metadata_value(array, source, otc__jget(value, numeric[i]), path)) return 0;
    }
    models = otc__jget(metadata, "harmonic_models_json");
    if (cJSON_IsString(models)) {
        if (otc__json_parse_st(models->valuestring, otc__jstr_len(models), &decoded) == OTC_E_NOMEM) return 0;
        models = decoded;
    }
    for (pass = 0; pass < 2; pass++) {
        model_index = 0;
        if (cJSON_IsArray(models)) cJSON_ArrayForEach(model, models) {
            if (!pass) {
                value = otc__jget(model, "datum");
                snprintf(path, sizeof path, "%s[\"harmonic_models_json\"]%s[%d][\"datum\"]", base, decoded ? "::json" : "", model_index);
            } else {
                value = otc__jget(otc__jget(otc__jget(otc__jget(model, "source_observations"), "declared_input"), "measurement"), "datum");
                snprintf(path, sizeof path, "%s[\"harmonic_models_json\"]%s[%d][\"source_observations\"][\"declared_input\"][\"measurement\"][\"datum\"]", base, decoded ? "::json" : "", model_index);
            }
            if (!discovery_metadata_value(array, source, value, path)) { cJSON_Delete(decoded); return 0; }
            model_index++;
        }
    }
    cJSON_Delete(decoded);
    return 1;
}

static int discovery_nonempty(const cJSON *value)
{
    if (!value || cJSON_IsNull(value)) return 0;
    if (cJSON_IsString(value)) return otc__jstr_len(value) > 0;
    if (cJSON_IsArray(value) || cJSON_IsObject(value)) return cJSON_GetArraySize(value) > 0;
    return 1;
}

static int discovery_fact(cJSON *array, const char *path, const cJSON *value)
{
    cJSON *fact;
    const cJSON *existing;
    if (!value) return 1;
    cJSON_ArrayForEach(existing, array)
        if (otc__jstr_is(otc__jstr_item(existing, "field_path"), path) && cJSON_Compare(otc__jget(existing, "value"), value, 1)) return 1;
    fact = cJSON_CreateObject();
    if (!fact) return 0;
    if (!discovery_string(fact, "field_path", path) || !discovery_copy(fact, "value", value)) { cJSON_Delete(fact); return 0; }
    return discovery_append(array, fact);
}

static int discovery_fact_member(cJSON *array, const cJSON *object, const char *base, const char *key, int nonempty)
{
    const cJSON *value = otc__jget(object, key);
    char *escaped = otc__json_escape_n(key, strlen(key)), *path;
    size_t size;
    int ok;
    if (!escaped) return 0;
    if (!value || (nonempty && !discovery_nonempty(value))) { free(escaped); return 1; }
    size = strlen(base) + strlen(escaped) + 3;
    path = malloc(size); if (!path) { free(escaped); return 0; }
    snprintf(path, size, "%s[%s]", base, escaped); free(escaped);
    ok = discovery_fact(array, path, value); free(path); return ok;
}

static int discovery_basis_order(const void *a, const void *b)
{
    return strcmp((*(const cJSON *const *)a)->string, (*(const cJSON *const *)b)->string);
}

static cJSON *discovery_qualifications(const otc_release *rel, const otc_station_t *station,
                                      const cJSON *owner, const cJSON *source, const char *base)
{
    static const char *detail[] = {"flags", "limitations", "reliability", "fallback"};
    static const char *licence_keys[] = {"licence_id", "upstream_licence_id"};
    cJSON *array = cJSON_CreateArray();
    const cJSON *datum = otc__jget(owner, "datum"), *basis = otc__jget(datum, "basis"), *value;
    const cJSON **ordered = NULL;
    char path[1024], datum_path[160];
    size_t i, j, n = (size_t)cJSON_GetArraySize(basis);
    if (!array) return NULL;
    value = otc__jget(owner, "qc_status");
    if (value && !otc__jstr_is(value, "ok") && !discovery_fact_member(array, owner, base, "qc_status", 0)) goto failed;
    if (!discovery_fact_member(array, owner, base, "qc_flags", 1) ||
        !discovery_fact_member(array, owner, base, "fallback", 0) || !discovery_fact_member(array, owner, base, "vintage", 0)) goto failed;
    snprintf(datum_path, sizeof datum_path, "%s[\"datum\"]", base);
    for (i = 0; i < sizeof detail / sizeof detail[0]; i++)
        if (!discovery_fact_member(array, datum, datum_path, detail[i], 1)) goto failed;
    if (n) { ordered = malloc(n * sizeof *ordered); if (!ordered) goto failed; }
    i = 0; cJSON_ArrayForEach(value, basis) ordered[i++] = value;
    qsort(ordered, n, sizeof *ordered, discovery_basis_order);
    for (i = 0; i < n; i++) {
        char *escaped = otc__json_escape_n(ordered[i]->string, strlen(ordered[i]->string)), *basis_path;
        size_t size;
        if (!escaped) goto failed;
        size = strlen(datum_path) + strlen(escaped) + sizeof "[\"basis\"][]";
        basis_path = malloc(size); if (!basis_path) { free(escaped); goto failed; }
        snprintf(basis_path, size, "%s[\"basis\"][%s]", datum_path, escaped); free(escaped);
        value = otc__jget(ordered[i], "kind");
        if (value && !otc__jstr_is(value, "published") && !discovery_fact_member(array, ordered[i], basis_path, "kind", 0)) { free(basis_path); goto failed; }
        for (j = 0; j < sizeof detail / sizeof detail[0]; j++)
            if (!discovery_fact_member(array, ordered[i], basis_path, detail[j], 1)) { free(basis_path); goto failed; }
        free(basis_path);
    }
    i = 0;
    cJSON_ArrayForEach(value, otc__jget(station->root, "source_records")) {
        if (value == source && otc__jget(source, "disposition") && !otc__jstr_is(otc__jstr_item(source, "disposition"), "retained")) {
            snprintf(path, sizeof path, "$[\"source_records\"][%zu][\"disposition\"]", i);
            if (!discovery_fact(array, path, otc__jget(source, "disposition"))) goto failed;
        }
        i++;
    }
    for (j = 0; j < sizeof licence_keys / sizeof licence_keys[0]; j++) {
        const cJSON *id = otc__jstr_item(owner, licence_keys[j]);
        i = 0;
        cJSON_ArrayForEach(value, otc__jget(rel->meta, "licences")) {
            const cJSON *commercial = otc__jget(value, "commercial_use");
            if (id && otc__jstr_same(id, otc__jstr_item(value, "licence_id")) && commercial && !cJSON_IsTrue(commercial)) {
                snprintf(path, sizeof path, "$release[\"licences\"][%zu][\"commercial_use\"]", i);
                if (!discovery_fact(array, path, commercial)) goto failed;
            }
            i++;
        }
    }
    free(ordered); return array;
failed:
    free(ordered); cJSON_Delete(array); return NULL;
}

static int discovery_limit(cJSON *array, const cJSON *value)
{
    const cJSON *item;
    if (!cJSON_IsString(value) || !otc__jstr_len(value)) return 1;
    cJSON_ArrayForEach(item, array) if (otc__jstr_same(item, value)) return 1;
    return discovery_append(array, otc__json_dup(value));
}

static int discovery_limits(cJSON *array, const cJSON *owner)
{
    const char *keys[] = {"flags", "limitations"};
    const cJSON *value;
    size_t i;
    for (i = 0; i < sizeof keys / sizeof keys[0]; i++)
        cJSON_ArrayForEach(value, otc__jget(owner, keys[i])) if (!discovery_limit(array, value)) return 0;
    cJSON_ArrayForEach(value, otc__jget(otc__jget(owner, "reliability"), "limitations")) if (!discovery_limit(array, value)) return 0;
    return discovery_limit(array, otc__jget(otc__jget(owner, "fallback"), "reason"));
}

static int discovery_alternative(cJSON *array, const otc_release *rel, const otc_station_t *station, const cJSON *owner,
                                 const char *kind, const cJSON *offset_id, const char *path)
{
    cJSON *entry = cJSON_CreateObject();
    const cJSON *datum = otc__jget(owner, "datum");
    if (!entry) return 0;
    if (!discovery_string(entry, "kind", kind) ||
        !discovery_copy(entry, "set_id", !strcmp(kind, "set") ? otc__jget(owner, "set_id") : NULL) ||
        !discovery_copy(entry, "offset_id", offset_id) ||
        !discovery_copy(entry, "reference_station_id", !strcmp(kind, "offset") ? otc__jget(owner, "reference_station_id") : NULL) ||
        !discovery_copy(entry, "chart_datum", otc__jget(datum, "chart_datum")) ||
        !discovery_copy(entry, "datum", datum) ||
        !discovery_add(entry, "qualifications", discovery_qualifications(rel, station, owner,
            !strcmp(kind, "set") ? discovery_source(station, owner) : NULL, path))) {
        cJSON_Delete(entry); return 0;
    }
    return discovery_append(array, entry);
}

otc_status otc_datum_sources_json(otc_release *rel, const otc_station_t *station,
                                 const char *set_id, char *buf, size_t len, size_t *needed)
{
    const otc_set *selected;
    const cJSON *owner, *source, *candidate, *datum, *offsets, *chart, *basis, *value;
    cJSON *result = NULL, *binding, *declarations, *alternatives, *limitations;
    otc_status status = OTC_E_NOMEM;
    size_t i, j;
    char path[160];
    int bound, has_offsets;
    if (needed) *needed = 0;
    if (buf && len) buf[0] = '\0';
    if (!rel || !station || station->rel != rel || (!buf && len)) return OTC_E_INVALID_ARGUMENT;
    selected = station->rec;
    if (set_id) {
        selected = NULL;
        for (i = 0; i < station->n_sets; i++)
            if (otc__jstr_is(otc__jstr_item(station->sets[i].json, "set_id"), set_id)) { selected = &station->sets[i]; break; }
        if (!selected || (rel->commercial_only && (!selected->lic || !selected->lic->commercial_use)))
            return otc__fail(rel, OTC_E_INVALID_ARGUMENT, "set_id is unavailable%s", rel->commercial_only ? " (commercial_only)" : "");
    }
    offsets = otc__jget(station->root, "subordinate_offsets");
    has_offsets = cJSON_IsObject(offsets);
    owner = selected ? selected->json : has_offsets ? offsets : NULL;
    datum = otc__jget(owner, "datum"); chart = otc__jstr_item(datum, "chart_datum");
    value = chart ? otc__jget(otc__jget(datum, "named"), chart->valuestring) : NULL;
    bound = chart && otc__jstr_len(chart) && (selected ?
        (cJSON_IsNumber(value) && isfinite(value->valuedouble) && (isfinite(otc__jnum(datum, "msl_offset_m")) || otc__jstr_is(otc__jstr_item(datum, "zero"), "harmonic_mean"))) :
        (has_offsets && otc__jstr_is(otc__jstr_item(datum, "zero"), "chart_datum")));
    basis = chart ? otc__jget(otc__jget(datum, "basis"), chart->valuestring) : NULL;
    result = cJSON_CreateObject();
    if (!result || !discovery_copy(result, "station_id", otc__jget(station->root, "station_id")) ||
        !discovery_copy(result, "selected_set_id", selected ? otc__jget(selected->json, "set_id") : NULL)) goto done;
    binding = cJSON_AddObjectToObject(result, "prediction_binding");
    declarations = cJSON_AddArrayToObject(result, "declarations"); alternatives = cJSON_AddArrayToObject(result, "alternative_paths");
    if (!binding || !declarations || !alternatives) goto done;
    limitations = cJSON_CreateArray();
    if (!limitations) goto done;
    value = otc__jget(basis, "kind");
    if (!discovery_limits(limitations, datum) ||
        (value && !otc__jstr_is(value, "published") && !discovery_limit(limitations, value)) ||
        !discovery_limits(limitations, basis)) { cJSON_Delete(limitations); goto done; }
    if (!bound && selected && otc__jstr_is(otc__jstr_item(selected->json, "source"), "fes2022") &&
        otc__jstr_is(otc__jstr_item(selected->json, "source_type"), "model")) {
        cJSON *marker = cJSON_CreateString("model_zero_not_bound_to_chart_datum");
        int ok = marker && discovery_limit(limitations, marker); cJSON_Delete(marker);
        if (!ok) { cJSON_Delete(limitations); goto done; }
    }
    if (!discovery_copy(binding, "chart_datum", bound ? chart : NULL) ||
        !discovery_string(binding, "status", !bound ? "unbound" : cJSON_GetArraySize(limitations) ? "qualified" : "bound")) { cJSON_Delete(limitations); goto done; }
    if (!discovery_add(binding, "limitations", limitations)) goto done;
    i = 0;
    cJSON_ArrayForEach(source, otc__jget(station->root, "source_records")) {
        j = 0;
        cJSON_ArrayForEach(candidate, otc__jget(source, "retained_datums")) {
            const cJSON *genuine_id = discovery_candidate_set(station, source, candidate);
            if (cJSON_IsNull(candidate)) { j++; continue; }
            if (!genuine_id || !set_id || otc__jstr_is(genuine_id, set_id)) {
                snprintf(path, sizeof path, "$[\"source_records\"][%zu][\"retained_datums\"][%zu]", i, j);
                if (!discovery_declaration(declarations, source, source, genuine_id ? "set" : "station", genuine_id, path, candidate)) goto done;
            }
            j++;
        }
        if (!discovery_metadata(declarations, source, i)) goto done;
        i++;
    }
    for (i = 0; i < station->n_sets; i++) {
        owner = station->sets[i].json; datum = otc__jget(owner, "datum");
        snprintf(path, sizeof path, "$[\"constant_sets\"][%zu]", i);
        if (!discovery_alternative(alternatives, rel, station, owner, "set", NULL, path)) goto done;
        if (!datum || (set_id && !otc__jstr_is(otc__jstr_item(owner, "set_id"), set_id))) continue;
        snprintf(path, sizeof path, "$[\"constant_sets\"][%zu][\"datum\"]", i);
        if (!discovery_declaration(declarations, owner, discovery_source(station, owner), "set", otc__jget(owner, "set_id"), path, datum)) goto done;
    }
    if (has_offsets) {
        const cJSON *id = otc__jget(offsets, "offset_id");
        const char *station_id = otc__jstr(station->root, "station_id");
        const char *reference_id = otc__jstr(offsets, "reference_station_id");
        char *route = NULL;
        cJSON *generated = NULL;
        if (!id && station_id && reference_id) {
            size_t size = strlen(station_id) + strlen(reference_id) + sizeof "/subordinate-offsets/";
            route = malloc(size); if (!route) goto done;
            snprintf(route, size, "%s/subordinate-offsets/%s", station_id, reference_id);
            generated = cJSON_CreateString(route); free(route);
            if (!generated) goto done;
            id = generated;
        }
        if (!discovery_alternative(alternatives, rel, station, offsets, "offset", id, "$[\"subordinate_offsets\"]")) { cJSON_Delete(generated); goto done; }
        cJSON_Delete(generated);
        datum = otc__jget(offsets, "datum");
        if (!set_id && datum && !discovery_declaration(declarations, offsets, offsets, "offset", NULL, "$[\"subordinate_offsets\"][\"datum\"]", datum)) goto done;
    }
    i = 0;
    cJSON_ArrayForEach(candidate, otc__jget(station->root, "subordinate_offset_alternatives")) {
        owner = otc__jget(candidate, "offsets");
        snprintf(path, sizeof path, "$[\"subordinate_offset_alternatives\"][%zu][\"offsets\"]", i);
        if (!discovery_alternative(alternatives, rel, station, owner, "offset", otc__jget(candidate, "offset_id"), path)) goto done;
        datum = otc__jget(owner, "datum");
        snprintf(path, sizeof path, "$[\"subordinate_offset_alternatives\"][%zu][\"offsets\"][\"datum\"]", i);
        if (!set_id && datum && !discovery_declaration(declarations, owner, owner, "offset", NULL, path, datum)) goto done;
        i++;
    }
    status = otc__copy_json(result, buf, len, needed);
done:
    cJSON_Delete(result);
    return status;
}

otc_status otc_station_recommended_set(const otc_station_t *st, const otc_set **out)
{
    if (!st || !out) return OTC_E_INVALID_ARGUMENT;
    *out = st->rec;
    return st->rec ? OTC_OK : OTC_E_NOT_FOUND;
}

size_t otc_station_set_count(const otc_station_t *st, bool include_no_constants)
{
    if (!st) return 0;
    return include_no_constants ? st->n_all : st->n_usable;
}

otc_status otc_station_set_at(const otc_station_t *st, bool include_no_constants, size_t i, const otc_set **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!st || !out || i >= otc_station_set_count(st, include_no_constants)) return OTC_E_INVALID_ARGUMENT;
    *out = include_no_constants ? st->order_all[i] : st->order_usable[i];
    return OTC_OK;
}

otc_status otc_station_set(const otc_station_t *st, const char *set_id, const otc_set **out)
{
    size_t i;
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!st || !out || !set_id) return OTC_E_INVALID_ARGUMENT;
    for (i = 0; i < st->n_sets; i++) {
        if (otc__jstr_is(otc__jstr_item(st->sets[i].json, "set_id"), set_id)) { *out = &st->sets[i]; return OTC_OK; }
    }
    return OTC_E_NOT_FOUND;
}

otc_status otc_station_offsets(const otc_station_t *st, otc_offsets_t *out)
{
    const cJSON *off;
    if (!st || !out || out->struct_size < sizeof *out) return OTC_E_INVALID_ARGUMENT;
    /* every field is set, also on NOT_FOUND: no value from an earlier call stays */
    out->reference_station_id = NULL;
    out->time_offset_high_min = out->time_offset_low_min = NAN;
    out->height_offset_high = out->height_offset_low = NAN;
    out->height_adjusted_type = OTC_HEIGHT_ADJUSTED_TYPE_UNSET;
    out->licence_id = NULL;
out->offset_id = out->source = out->source_version = out->source_record_id = NULL;
out->source_type = OTC_SOURCE_TYPE_UNSET; out->qc_status = OTC_QC_STATUS_UNSET;
out->qc_flags = NULL; out->qc_flags_count = 0;
out->fallback = NULL; out->vintage = NULL; out->provenance = NULL;
off = otc__jget(st->root, "subordinate_offsets");

    if (!cJSON_IsObject(off)) return OTC_E_NOT_FOUND;
    out->reference_station_id = otc__jstr(off, "reference_station_id");
    out->time_offset_high_min = otc__jnum(off, "time_offset_high_min");
    out->time_offset_low_min = otc__jnum(off, "time_offset_low_min");
    out->height_offset_high = otc__jnum(off, "height_offset_high");
    out->height_offset_low = otc__jnum(off, "height_offset_low");
    out->height_adjusted_type = otc__parse_height_adjusted_type(otc__jstr(off, "height_adjusted_type"));
    out->licence_id = otc__jstr(off, "licence_id");
    out->offset_id = otc__jstr(off, "offset_id"); out->source = otc__jstr(off, "source");
    out->source_version = otc__jstr(off, "source_version"); out->source_record_id = otc__jstr(off, "source_record_id");
    out->source_type = otc__parse_source_type(otc__jstr(off, "source_type"));
    out->qc_status = otc__parse_qc_status(otc__jstr(off, "qc_status"));
    out->qc_flags = st->offset_flags; out->qc_flags_count = st->n_offset_flags;
    if (st->offset_fallback.json) out->fallback = &st->offset_fallback;
    if (st->offset_vintage.json) out->vintage = &st->offset_vintage;
    if (st->offset_provenance.json) out->provenance = &st->offset_provenance;

    return OTC_OK;
}

size_t otc_station_validation_count(const otc_station_t *st) { return st ? st->n_val : 0; }

otc_status otc_station_validation_at(const otc_station_t *st, size_t i, const otc_validation_t **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!st || !out || i >= st->n_val) return OTC_E_INVALID_ARGUMENT;
    *out = &st->val[i];
    return OTC_OK;
}

/* ------------------------------------------------------------- tombstones */

#define TB_STR(NAME, KEY)                                                                      \
    otc_status NAME(const otc_tombstone_t *t, char *buf, size_t len, size_t *needed)           \
    {                                                                                          \
        return t ? otc__copy_member(t->root, KEY, buf, len, needed) : OTC_E_INVALID_ARGUMENT; \
    }
TB_STR(otc_tombstone_station_id, "station_id")
TB_STR(otc_tombstone_name, "name")
TB_STR(otc_tombstone_removed_in, "removed_in")
TB_STR(otc_tombstone_merged_into, "merged_into")
TB_STR(otc_tombstone_detail, "detail")

otc_removed_reason otc_tombstone_removed_reason(const otc_tombstone_t *t)
{
    return t ? otc__parse_removed_reason(otc__jstr(t->root, "removed_reason")) : OTC_REMOVED_REASON_UNSET;
}

otc_station_status_t otc_tombstone_status(const otc_tombstone_t *t)
{
    return t ? otc__parse_station_status(otc__jstr(t->root, "status")) : OTC_STATION_STATUS_UNSET;
}

otc_status otc_tombstone_raw_json(const otc_tombstone_t *t, char *buf, size_t len, size_t *needed)
{
    return t ? otc__copy_json(t->root, buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}

/* ------------------------------------------------------------------- sets */

#define SET_STR(NAME, KEY)                                                                     \
    otc_status NAME(const otc_set *s, char *buf, size_t len, size_t *needed)                   \
    {                                                                                          \
        return s ? otc__copy_member(s->json, KEY, buf, len, needed) : OTC_E_INVALID_ARGUMENT; \
    }
SET_STR(otc_set_set_id, "set_id")
SET_STR(otc_set_source, "source")
SET_STR(otc_set_source_record_id, "source_record_id")
SET_STR(otc_set_source_version, "source_version")

otc_source_type otc_set_source_type(const otc_set *s)
{
    return s ? otc__parse_source_type(otc__jstr(s->json, "source_type")) : OTC_SOURCE_TYPE_UNSET;
}
otc_quantity otc_set_quantity(const otc_set *s)
{
    return s ? otc__parse_quantity(otc__jstr(s->json, "quantity")) : OTC_QUANTITY_UNSET;
}
otc_qc_status otc_set_qc_status(const otc_set *s)
{
    return s ? otc__parse_qc_status(otc__jstr(s->json, "qc_status")) : OTC_QC_STATUS_UNSET;
}
bool otc_set_is_recommended(const otc_set *s) { return s && s->recommended; }

otc_status otc_set_raw_json(const otc_set *s, char *buf, size_t len, size_t *needed)
{
    return s ? otc__copy_json(s->json, buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}

otc_status otc_set_record_span(const otc_set *s, const otc_record_span **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out) return OTC_E_INVALID_ARGUMENT;
    *out = s->has_span ? &s->span : NULL;
    return s->has_span ? OTC_OK : OTC_E_NOT_FOUND;
}
otc_status otc_record_span_start(const otc_record_span *rs, char *buf, size_t len, size_t *needed)
{
    return rs ? otc__copy_member(rs->json, "start", buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}
otc_status otc_record_span_end(const otc_record_span *rs, char *buf, size_t len, size_t *needed)
{
    return rs ? otc__copy_member(rs->json, "end", buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}
int64_t otc_record_span_good_samples(const otc_record_span *rs) { return rs ? otc__jint(rs->json, "good_samples") : -1; }

otc_status otc_set_datum(const otc_set *s, const otc_datum **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out) return OTC_E_INVALID_ARGUMENT;
    *out = s->has_datum ? &s->datum : NULL;
    return s->has_datum ? OTC_OK : OTC_E_NOT_FOUND;
}
double otc_datum_msl_offset_m(const otc_datum *d) { return d ? otc__jnum(d->json, "msl_offset_m") : NAN; }
size_t otc_datum_named_count(const otc_datum *d)
{
    const cJSON *n = d ? otc__jget(d->json, "named") : NULL;
    return cJSON_IsObject(n) ? (size_t)cJSON_GetArraySize(n) : 0;
}
otc_status otc_datum_named_at(const otc_datum *d, size_t i, char *name, size_t len, size_t *needed, double *value)
{
    const cJSON *n, *x;
    if (!d || !value || i >= otc_datum_named_count(d)) return OTC_E_INVALID_ARGUMENT;
    n = otc__jget(d->json, "named");
    x = cJSON_GetArrayItem(n, (int)i);
    *value = cJSON_IsNumber(x) ? x->valuedouble : NAN;
    return otc__copy_str(x->string, name, len, needed);
}

size_t otc_set_qc_flag_count(const otc_set *s) { return s ? s->n_flags : 0; }
otc_status otc_set_qc_flag_at(const otc_set *s, size_t i, const otc_qc_flag **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out || i >= s->n_flags) return OTC_E_INVALID_ARGUMENT;
    *out = &s->flags[i];
    return OTC_OK;
}
otc_qc_flag_kind otc_qc_flag_flag(const otc_qc_flag *f)
{
    return f ? otc__parse_qc_flag(otc__jstr(f->json, "flag")) : OTC_QC_FLAG_UNSET;
}
otc_status otc_qc_flag_reason(const otc_qc_flag *f, char *buf, size_t len, size_t *needed)
{
    return f ? otc__copy_member(f->json, "reason", buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}
otc_status otc_qc_flag_values_json(const otc_qc_flag *f, char *buf, size_t len, size_t *needed)
{
    return f ? otc__copy_json(otc__jget(f->json, "values"), buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}

size_t otc_set_dropped_count(const otc_set *s) { return s ? s->n_drops : 0; }
otc_status otc_set_dropped_at(const otc_set *s, size_t i, const otc_dropped **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out || i >= s->n_drops) return OTC_E_INVALID_ARGUMENT;
    *out = &s->drops[i];
    return OTC_OK;
}
otc_status otc_dropped_name(const otc_dropped *d, char *buf, size_t len, size_t *needed)
{
    return d ? otc__copy_member(d->json, "name", buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}
otc_dropped_reason otc_dropped_dropped_reason(const otc_dropped *d)
{
    return d ? otc__parse_dropped_reason(otc__jstr(d->json, "dropped_reason")) : OTC_DROPPED_REASON_UNSET;
}
otc_status otc_dropped_detail(const otc_dropped *d, char *buf, size_t len, size_t *needed)
{
    return d ? otc__copy_member(d->json, "detail", buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}

otc_status otc_set_convention(const otc_set *s, const otc_convention **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out) return OTC_E_INVALID_ARGUMENT;
    *out = s->conv;
    return s->conv ? OTC_OK : OTC_E_NOT_FOUND;
}
otc_status otc_set_licence(const otc_set *s, const otc_licence **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out) return OTC_E_INVALID_ARGUMENT;
    *out = s->lic;
    return s->lic ? OTC_OK : OTC_E_NOT_FOUND;
}

static const cJSON *prov_of(const otc_set *s)
{
    const cJSON *p = otc__jget(s->json, "provenance");
    return cJSON_IsObject(p) ? p : NULL;
}

otc_status otc_set_provenance_field(const otc_set *s, const char *field, char *buf, size_t len, size_t *needed)
{
    const cJSON *v;
    if (!s || !field) return OTC_E_INVALID_ARGUMENT;
    v = otc__jget(prov_of(s), field);
    if (cJSON_IsString(v)) return otc__copy_jstr(v, buf, len, needed);
    return otc__copy_json(v, buf, len, needed);
}

otc_status otc_set_provenance_json(const otc_set *s, char *buf, size_t len, size_t *needed)
{
    const cJSON *p;
    if (!s) return OTC_E_INVALID_ARGUMENT;
    p = prov_of(s);
    return otc__copy_json(p, buf, len, needed);   /* absent: OTC_E_NOT_FOUND, as for every other value */
}

#define PROV_STR(NAME, KEY)                                                                    \
    otc_status NAME(const otc_set *s, char *buf, size_t len, size_t *needed)                   \
    {                                                                                          \
        return s ? otc__copy_member(prov_of(s), KEY, buf, len, needed) : OTC_E_INVALID_ARGUMENT; \
    }
#define PROV_JSON(NAME, KEY)                                                                   \
    otc_status NAME(const otc_set *s, char *buf, size_t len, size_t *needed)                   \
    {                                                                                          \
        return s ? otc__copy_json(otc__jget(prov_of(s), KEY), buf, len, needed) : OTC_E_INVALID_ARGUMENT; \
    }
PROV_STR(otc_set_provenance_adapter_version, "adapter_version")
PROV_STR(otc_set_provenance_selection_reason, "selection_reason")
PROV_STR(otc_set_provenance_carried_from_release, "carried_from_release")
PROV_JSON(otc_set_provenance_input_sha256_json, "input_sha256")
PROV_JSON(otc_set_provenance_decision_json, "decision")

otc_status otc_set_provenance_build(const otc_set *s, const otc_provenance_build **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out) return OTC_E_INVALID_ARGUMENT;
    *out = s->has_build ? &s->build : NULL;
    return s->has_build ? OTC_OK : OTC_E_NOT_FOUND;
}

#define BUILD_STR(NAME, KEY)                                                                   \
    otc_status NAME(const otc_provenance_build *b, char *buf, size_t len, size_t *needed)      \
    {                                                                                          \
        return b ? otc__copy_member(b->json, KEY, buf, len, needed) : OTC_E_INVALID_ARGUMENT; \
    }
/* A build time; one that is not an RFC 3339 time with real calendar fields is
 * not found (null), and the station still loads. */
#define BUILD_TIME(NAME, KEY)                                                                  \
    otc_status NAME(const otc_provenance_build *b, char *buf, size_t len, size_t *needed)      \
    {                                                                                          \
        const char *v;                                                                         \
        char t[21];                                                                            \
        if (!b) return OTC_E_INVALID_ARGUMENT;                                                 \
        v = otc__jstr(b->json, KEY);                                                           \
        return otc__copy_str(v && otc__utc_time(v, t) ? v : NULL, buf, len, needed);           \
    }
BUILD_STR(otc_provenance_build_build_commit, "build_commit")
BUILD_TIME(otc_provenance_build_built_at, "built_at")
BUILD_TIME(otc_provenance_build_fetched_at, "fetched_at")
BUILD_STR(otc_provenance_build_run_id, "run_id")

otc_status otc_provenance_build_tool_versions_json(const otc_provenance_build *b, char *buf, size_t len,
                                                   size_t *needed)
{
    return b ? otc__copy_json(otc__jget(b->json, "tool_versions"), buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}

/* ---------------------------------------------------------------- time base */

/* time_base.correction, or NULL when it is null or absent */
static const cJSON *correction_of(const otc_time_base_t *tb)
{
    const cJSON *c = tb ? otc__jget(tb->json, "correction") : NULL;
    return cJSON_IsObject(c) ? c : NULL;
}

otc_status otc_set_time_base(const otc_set *s, const otc_time_base_t **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out) return OTC_E_INVALID_ARGUMENT;
    *out = s->has_tb ? &s->tb : NULL;
    return s->has_tb ? OTC_OK : OTC_E_NOT_FOUND;
}

otc_time_base_code_t otc_time_base_code(const otc_time_base_t *tb)
{
    return tb ? otc__parse_time_base_code(otc__jstr(tb->json, "code")) : OTC_TIME_BASE_CODE_UNSET;
}

#define TIMEBASE_STR(NAME, OBJ, KEY)                                                           \
    otc_status NAME(const otc_time_base_t *tb, char *buf, size_t len, size_t *needed)          \
    {                                                                                          \
        return tb ? otc__copy_member(OBJ, KEY, buf, len, needed) : OTC_E_INVALID_ARGUMENT; \
    }
TIMEBASE_STR(otc_time_base_reason, tb->json, "reason")
TIMEBASE_STR(otc_time_base_declared, tb->json, "declared")
TIMEBASE_STR(otc_time_base_published, tb->json, "published")
TIMEBASE_STR(otc_time_base_decided_in, tb->json, "decided_in")
TIMEBASE_STR(otc_time_base_decided_build_commit, tb->json, "decided_build_commit")
TIMEBASE_STR(otc_time_base_correction_from, correction_of(tb), "from")
TIMEBASE_STR(otc_time_base_correction_to, correction_of(tb), "to")

otc_status otc_time_base_correction_json(const otc_time_base_t *tb, char *buf, size_t len, size_t *needed)
{
    return tb ? otc__copy_json(correction_of(tb), buf, len, needed) : OTC_E_INVALID_ARGUMENT;
}

static const cJSON *months_of(const otc_time_base_t *tb)
{
    const cJSON *m = tb ? otc__jget(tb->json, "months_dropped") : NULL;
    return cJSON_IsArray(m) ? m : NULL;
}

size_t otc_time_base_months_dropped_count(const otc_time_base_t *tb)
{
    const cJSON *m = months_of(tb);
    return m ? (size_t)cJSON_GetArraySize(m) : 0;
}

otc_status otc_time_base_months_dropped_at(const otc_time_base_t *tb, size_t i, char *buf, size_t len, size_t *needed)
{
    const cJSON *x;
    if (!tb || i >= otc_time_base_months_dropped_count(tb)) return OTC_E_INVALID_ARGUMENT;
    x = cJSON_GetArrayItem(months_of(tb), (int)i);
    return cJSON_IsString(x) ? otc__copy_jstr(x, buf, len, needed) : otc__copy_json(x, buf, len, needed);
}

size_t otc_time_base_evidence_count(const otc_time_base_t *tb) { return tb ? tb->n_ev : 0; }

otc_status otc_time_base_evidence_at(const otc_time_base_t *tb, size_t i, const otc_time_base_evidence **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!tb || !out || i >= tb->n_ev) return OTC_E_INVALID_ARGUMENT;
    *out = &tb->ev[i];
    return OTC_OK;
}

#define EVIDENCE_STR(NAME, KEY)                                                                \
    otc_status NAME(const otc_time_base_evidence *ev, char *buf, size_t len, size_t *needed)   \
    {                                                                                          \
        return ev ? otc__copy_member(ev->json, KEY, buf, len, needed) : OTC_E_INVALID_ARGUMENT; \
    }
EVIDENCE_STR(otc_time_base_evidence_comparator_kind, "comparator_kind")
EVIDENCE_STR(otc_time_base_evidence_comparator_id, "comparator_id")
EVIDENCE_STR(otc_time_base_evidence_detail, "detail")

double otc_time_base_evidence_distance_km(const otc_time_base_evidence *ev)
{
    return ev ? otc__jnum(ev->json, "distance_km") : NAN;
}

double otc_time_base_evidence_lag_min(const otc_time_base_evidence *ev)
{
    return ev ? otc__jnum(ev->json, "lag_min") : NAN;
}

size_t otc_set_validation_count(const otc_set *s) { return s ? s->n_val : 0; }
otc_status otc_set_validation_at(const otc_set *s, size_t i, const otc_validation_t **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out || i >= s->n_val) return OTC_E_INVALID_ARGUMENT;
    *out = s->val[i];
    return OTC_OK;
}

size_t otc_set_constituent_count(const otc_set *s) { return s ? s->n_cons : 0; }
otc_status otc_set_constituent_at(const otc_set *s, size_t i, const otc_constituent_t **out)
{
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out || i >= s->n_cons) return OTC_E_INVALID_ARGUMENT;
    *out = &s->cons[i];
    return OTC_OK;
}
otc_status otc_set_constituent(const otc_set *s, const char *name, const otc_constituent_t **out)
{
    const cJSON *cons = s ? otc__jget(s->json, "constituents") : NULL, *x;
    size_t i;
    if (out) *out = NULL;   /* a failed call leaves no value behind */
    if (!s || !out || !name) return OTC_E_INVALID_ARGUMENT;
    if (!name[0]) return OTC_E_NOT_FOUND;   /* "" means absent in a constituent: it is no name to find */
    /* the name in full, from the line: a constituent with no name is not "", and a name
     * with a NUL inside is not the part before it */
    i = 0;
    if (!cJSON_IsArray(cons)) cons = NULL;
    cJSON_ArrayForEach(x, cons) {   /* s->cons[i] is the i-th item */
        if (i < s->n_cons && otc__jstr_is(otc__jstr_item(x, "name"), name)) {
            *out = &s->cons[i];
            return OTC_OK;
        }
        i++;
    }
    return OTC_E_NOT_FOUND;
}
otc_status otc_constituent_raw_json(const otc_set *s, size_t i, char *buf, size_t len, size_t *needed)
{
    const cJSON *cons;
    if (!s || i >= s->n_cons) return OTC_E_INVALID_ARGUMENT;
    cons = otc__jget(s->json, "constituents");
    return otc__copy_json(cJSON_GetArrayItem(cons, (int)i), buf, len, needed);
}

int otc_station_recommended_is_fallback(const otc_station_t *st)
{
    const cJSON *v = st ? otc__jget(st->root, "recommended_is_fallback") : NULL;
    return cJSON_IsBool(v) ? cJSON_IsTrue(v) : -1;
}
otc_status otc_set_fallback(const otc_set *set, const otc_fallback **out)
{
    if (out) *out = NULL;
    if (!set || !out) return OTC_E_INVALID_ARGUMENT;
    if (!set->fallback.json) return OTC_E_NOT_FOUND;
    *out = &set->fallback; return OTC_OK;
}
size_t otc_station_source_record_count(const otc_station_t *st) { return st ? st->n_source_records : 0; }
otc_status otc_station_source_record_at(const otc_station_t *st, size_t index, const otc_source_record **out)
{
    if (out) *out = NULL;
    if (!st || !out || index >= st->n_source_records) return OTC_E_INVALID_ARGUMENT;
    *out = &st->source_records[index]; return OTC_OK;
}

otc_fallback_reason_t otc_fallback_reason(const otc_fallback *v) { return v ? otc__parse_fallback_reason(otc__jstr(v->json, "reason")) : OTC_FALLBACK_REASON_UNSET; }

otc_status otc_fallback_basis(const otc_fallback *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "basis", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_fallback_otc_finding(const otc_fallback *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "otc_finding", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_fallback_preferred_set_id(const otc_fallback *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "preferred_set_id", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_fallback_raw_json(const otc_fallback *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_json(v->json, buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_source_record_source(const otc_source_record *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "source", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_source_record_source_version(const otc_source_record *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "source_version", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_source_record_source_record_id(const otc_source_record *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "source_record_id", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_source_role otc_source_record_role(const otc_source_record *v) { return v ? otc__parse_source_role(otc__jstr(v->json, "role")) : OTC_SOURCE_ROLE_UNSET; }

otc_source_disposition otc_source_record_disposition(const otc_source_record *v) { return v ? otc__parse_source_disposition(otc__jstr(v->json, "disposition")) : OTC_SOURCE_DISPOSITION_UNSET; }

otc_status otc_source_record_detail(const otc_source_record *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "detail", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_source_record_licence_id(const otc_source_record *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "licence_id", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_source_record_upstream_licence_id(const otc_source_record *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "upstream_licence_id", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_source_record_published_set_ids_json(const otc_source_record *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_json(otc__jget(v->json, "published_set_ids"), buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

size_t otc_source_record_published_set_id_count(const otc_source_record *v) { const cJSON *a = v ? otc__jget(v->json, "published_set_ids") : NULL; return cJSON_IsArray(a) ? (size_t)cJSON_GetArraySize(a) : 0; }
otc_status otc_source_record_published_set_id_at(const otc_source_record *v, size_t i, char *buf, size_t len, size_t *needed) { const cJSON *a = v ? otc__jget(v->json, "published_set_ids") : NULL; if (!v || i >= otc_source_record_published_set_id_count(v)) return OTC_E_INVALID_ARGUMENT; return otc__copy_jstr(cJSON_GetArrayItem(a, (int)i), buf, len, needed); }

otc_status otc_source_record_provenance_json(const otc_source_record *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_json(otc__jget(v->json, "provenance"), buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_source_record_original_metadata_json(const otc_source_record *v, char *buf, size_t len, size_t *needed) { if (!v) return OTC_E_INVALID_ARGUMENT; return otc__jget(v->json, "original_metadata") ? otc__copy_json(otc__jget(v->json, "original_metadata"), buf, len, needed) : otc__copy_str("{}", buf, len, needed); }

otc_status otc_source_record_original_harmonics_json(const otc_source_record *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_json(otc__jget(v->json, "original_harmonics"), buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_source_record_licence(const otc_source_record *v, const otc_licence **out) { if (out) *out = NULL; if (!v || !out) return OTC_E_INVALID_ARGUMENT; *out = otc__find_licence(v->rel, otc__jstr(v->json, "licence_id")); return *out ? OTC_OK : OTC_E_NOT_FOUND; }

otc_status otc_source_record_upstream_licence(const otc_source_record *v, const otc_licence **out) { if (out) *out = NULL; if (!v || !out) return OTC_E_INVALID_ARGUMENT; *out = otc__find_licence(v->rel, otc__jstr(v->json, "upstream_licence_id")); return *out ? OTC_OK : OTC_E_NOT_FOUND; }

otc_status otc_source_record_raw_json(const otc_source_record *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_json(v->json, buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

double otc_historical_offset_vintage_publication_year(const otc_historical_offset_vintage *v) { return v ? otc__jnum(v->json, "publication_year") : NAN; }

otc_status otc_historical_offset_vintage_source_lifecycle(const otc_historical_offset_vintage *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "source_lifecycle", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_vintage_removal_events_json(const otc_historical_offset_vintage *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_json(otc__jget(v->json, "removal_events"), buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_vintage_current_validity(const otc_historical_offset_vintage *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "current_validity", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_vintage_current_accuracy(const otc_historical_offset_vintage *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "current_accuracy", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_vintage_reference_2020_equivalence(const otc_historical_offset_vintage *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "reference_2020_equivalence", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_vintage_reference_2020_equivalence_sha256(const otc_historical_offset_vintage *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "reference_2020_equivalence_sha256", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_provenance_source_manifest_sha256(const otc_historical_offset_provenance *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "source_manifest_sha256", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_provenance_input_sha256_json(const otc_historical_offset_provenance *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_json(otc__jget(v->json, "input_sha256"), buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

size_t otc_historical_offset_provenance_input_sha256_count(const otc_historical_offset_provenance *v) { const cJSON *a = v ? otc__jget(v->json, "input_sha256") : NULL; return cJSON_IsArray(a) ? (size_t)cJSON_GetArraySize(a) : 0; }
otc_status otc_historical_offset_provenance_input_sha256_at(const otc_historical_offset_provenance *v, size_t i, char *buf, size_t len, size_t *needed) { const cJSON *a = v ? otc__jget(v->json, "input_sha256") : NULL; if (!v || i >= otc_historical_offset_provenance_input_sha256_count(v)) return OTC_E_INVALID_ARGUMENT; return otc__copy_jstr(cJSON_GetArrayItem(a, (int)i), buf, len, needed); }

otc_status otc_historical_offset_provenance_book(const otc_historical_offset_provenance *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "book", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

double otc_historical_offset_provenance_annual_table_row(const otc_historical_offset_provenance *v) { return v ? otc__jnum(v->json, "annual_table_row") : NAN; }

double otc_historical_offset_provenance_printed_page(const otc_historical_offset_provenance *v) { return v ? otc__jnum(v->json, "printed_page") : NAN; }

double otc_historical_offset_provenance_pdf_page(const otc_historical_offset_provenance *v) { return v ? otc__jnum(v->json, "pdf_page") : NAN; }

otc_status otc_historical_offset_provenance_raw_row_text(const otc_historical_offset_provenance *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "raw_row_text", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_provenance_raw_values_json(const otc_historical_offset_provenance *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "raw_values_json", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_provenance_id_crosswalk_json(const otc_historical_offset_provenance *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_json(otc__jget(v->json, "id_crosswalk"), buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_provenance_reference_binding_json(const otc_historical_offset_provenance *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_json(otc__jget(v->json, "reference_binding"), buf, len, needed) : OTC_E_INVALID_ARGUMENT; }

otc_status otc_historical_offset_provenance_acceptance_report_sha256(const otc_historical_offset_provenance *v, char *buf, size_t len, size_t *needed) { return v ? otc__copy_member(v->json, "acceptance_report_sha256", buf, len, needed) : OTC_E_INVALID_ARGUMENT; }
/* Source-bound NOAA2020 profiles. Current validity is never inferred. */
static int digest_string(const cJSON *v)
{
    size_t i;
    if (!cJSON_IsString(v) || otc__jstr_len(v) != 64) return 0;
    for (i = 0; i < 64; i++) if (!((v->valuestring[i] >= 'a' && v->valuestring[i] <= 'f') || (v->valuestring[i] >= '0' && v->valuestring[i] <= '9'))) return 0;
    return 1;
}
static int hashes(const cJSON *v)
{
    const cJSON *x, *y;
    if (!cJSON_IsArray(v) || !cJSON_GetArraySize(v)) return 0;
    cJSON_ArrayForEach(x, v) {
        if (!digest_string(x)) return 0;
        for (y = v->child; y != x; y = y->next) if (otc__jstr_same(x, y)) return 0;
    }
    return 1;
}
static int nonempty(const cJSON *o, const char *key)
{
    const char *s = otc__jstr(o, key);
    if (!s) return 0;
    for (; *s; s++) if (*s != ' ' && *s != '\t' && *s != '\r' && *s != '\n') return 1;
    return 0;
}
typedef struct historical_buffer { unsigned char *bytes; size_t len, cap; } historical_buffer;
static int historical_append(historical_buffer *b, const void *data, size_t n)
{
    unsigned char *next; size_t cap;
    if (n > 1048576 || b->len > 1048576 - n) return 0;
    if (b->len + n > b->cap) {
        cap = b->cap ? b->cap : 256;
        while (cap < b->len + n) cap *= 2;
        next = realloc(b->bytes, cap); if (!next) return 0;
        b->bytes = next; b->cap = cap;
    }
    memcpy(b->bytes + b->len, data, n); b->len += n;
    return 1;
}
static int historical_count(historical_buffer *b, size_t n)
{
    unsigned char bytes[4];
    if (n > UINT32_MAX) return 0;
    bytes[0] = (unsigned char)(n >> 24); bytes[1] = (unsigned char)(n >> 16);
    bytes[2] = (unsigned char)(n >> 8); bytes[3] = (unsigned char)n;
    return historical_append(b, bytes, 4);
}
static int historical_key_cmp(const void *a, const void *b)
{ return strcmp((*(const cJSON *const *)a)->string, (*(const cJSON *const *)b)->string); }
static int historical_encode(historical_buffer *b, const cJSON *v)
{
    const cJSON *item; const cJSON **items; size_t n, i; unsigned char bytes[8]; uint64_t bits; double number;
    if (cJSON_IsNull(v)) return historical_append(b, "Z", 1);
    if (cJSON_IsTrue(v)) return historical_append(b, "T", 1);
    if (cJSON_IsFalse(v)) return historical_append(b, "F", 1);
    if (cJSON_IsNumber(v)) {
        number = v->valuedouble; if (!isfinite(number)) return 0;
        if (number == 0) number = 0;
        memcpy(&bits, &number, sizeof bits);
        for (i = 0; i < 8; i++) bytes[i] = (unsigned char)(bits >> (56 - i * 8));
        return historical_append(b, "N", 1) && historical_append(b, bytes, 8);
    }
    if (cJSON_IsString(v)) {
        n = otc__jstr_len(v);
        return historical_append(b, "S", 1) && historical_count(b, n) && historical_append(b, v->valuestring, n);
    }
    if (cJSON_IsArray(v)) {
        n = (size_t)cJSON_GetArraySize(v);
        if (!historical_append(b, "A", 1) || !historical_count(b, n)) return 0;
        cJSON_ArrayForEach(item, v) if (!historical_encode(b, item)) return 0;
        return 1;
    }
    if (!cJSON_IsObject(v)) return 0;
    n = (size_t)cJSON_GetArraySize(v);
    items = calloc(n ? n : 1, sizeof *items); if (!items) return 0;
    i = 0; cJSON_ArrayForEach(item, v) { if (!item->string) { free(items); return 0; } items[i++] = item; }
    qsort(items, n, sizeof *items, historical_key_cmp);
    if (!historical_append(b, "O", 1) || !historical_count(b, n)) { free(items); return 0; }
    for (i = 0; i < n; i++) {
        size_t len = strlen(items[i]->string);
        if (!historical_append(b, "S", 1) || !historical_count(b, len) || !historical_append(b, items[i]->string, len) || !historical_encode(b, items[i])) { free(items); return 0; }
    }
    free(items); return 1;
}
static int historical_fields(cJSON *target, const cJSON *source, const char *const *keys)
{
    const cJSON *v; size_t i;
    if (!cJSON_IsObject(source)) return 0;
    for (i = 0; keys[i]; i++) {
        v = cJSON_GetObjectItemCaseSensitive(source, keys[i]);
        if (!v || !cJSON_AddItemReferenceToObject(target, keys[i], (cJSON *)v)) return 0;
    }
    return 1;
}
static int historical_projection(const cJSON *off, const char *anchor)
{
    static const char *const top[] = {"offset_id", "source", "source_type", "source_version", "source_record_id", "qc_status", "reference_station_id", "height_adjusted_type", "time_offset_high_min", "time_offset_low_min", "height_offset_high", "height_offset_low", "datum", NULL};
    static const char *const vk[] = {"publication_year", "source_lifecycle", "current_validity", "current_accuracy", "removal_events", NULL};
    static const char *const pk[] = {"source_manifest_sha256", "book", "annual_table_row", "printed_page", "pdf_page", "raw_row_text", NULL};
    static const char *const ck[] = {"legacy_id", "status", "modern_alias_verified", NULL};
    static const char *const rk[] = {"noaa_id", "station_id", "mapping_status", NULL};
    const cJSON *prov = otc__jget(off, "provenance");
    cJSON *root = cJSON_CreateObject(), *v = cJSON_CreateObject(), *p = cJSON_CreateObject(), *cross = cJSON_CreateObject(), *ref = cJSON_CreateObject();
    historical_buffer b = {0}; char hex[65]; int ok = 0;
    if (!root || !v || !p || !cross || !ref || !historical_fields(root, off, top) || !historical_fields(v, otc__jget(off, "vintage"), vk) || !historical_fields(p, prov, pk) || !historical_fields(cross, otc__jget(prov, "id_crosswalk"), ck) || !historical_fields(ref, otc__jget(prov, "reference_binding"), rk)) goto done;
    if (!cJSON_AddItemToObject(root, "vintage", v)) goto done;
    v = NULL;
    if (!cJSON_AddItemToObject(p, "id_crosswalk", cross)) goto done;
    cross = NULL;
    if (!cJSON_AddItemToObject(p, "reference_binding", ref)) goto done;
    ref = NULL;
    if (!cJSON_AddItemToObject(root, "provenance", p)) goto done;
    p = NULL;
    if (!historical_append(&b, "OTC-HISTORICAL-FIXED-V1", sizeof "OTC-HISTORICAL-FIXED-V1") || !historical_encode(&b, root)) goto done;
    otc__sha256_mem(b.bytes, b.len, hex); ok = !strcmp(hex, anchor);
done:
    free(b.bytes); cJSON_Delete(root); cJSON_Delete(v); cJSON_Delete(p); cJSON_Delete(cross); cJSON_Delete(ref);
    return ok;
}
int otc__historical_valid(const cJSON *off)
{
    const cJSON *vintage = otc__jget(off, "vintage"), *prov = otc__jget(off, "provenance"), *fallback = otc__jget(off, "fallback"), *flags = otc__jget(off, "qc_flags"), *flag;
    const char *id = otc__jstr(off, "offset_id"), *text = NULL;
    cJSON *raw = NULL;
    int valid;
    if (id && !strcmp(id, "noaa-2020-atlantic-table2-2513")) text = "b1e50c3627bc23655796779d408e5e6a64118ad067c8a1b7aaf3bac4aadcd160";
    if (id && !strcmp(id, "noaa-2020-pacific-table2-517")) text = "d852f7cc264fd813be51c05fabf7d1981b2db4965a3648da94c0a2dedc5ec185";
    if (!text || !nonempty(off, "licence_id") || !cJSON_IsArray(flags) || cJSON_GetArraySize(flags) != 1) return 0;
    flag = cJSON_GetArrayItem(flags, 0);
    if (!otc__jstr_is(otc__jstr_item(flag, "flag"), "fallback:historical_offsets") || (cJSON_GetObjectItemCaseSensitive(flag, "reason") && !nonempty(flag, "reason")) || !otc__jstr_is(otc__jstr_item(fallback, "reason"), "historical_offsets") || (cJSON_GetObjectItemCaseSensitive(fallback, "basis") && !nonempty(fallback, "basis")) || (cJSON_GetObjectItemCaseSensitive(fallback, "otc_finding") && !nonempty(fallback, "otc_finding")) || cJSON_GetObjectItemCaseSensitive(fallback, "preferred_set_id")) return 0;
    valid = historical_projection(off, text);
    if (!valid || !hashes(otc__jget(prov, "input_sha256")) || (cJSON_GetObjectItemCaseSensitive(prov, "acceptance_report_sha256") && !digest_string(otc__jget(prov, "acceptance_report_sha256")))) return 0;
    { const char *eq = otc__jstr(vintage, "reference_2020_equivalence");
      const cJSON *sha = cJSON_GetObjectItemCaseSensitive(vintage, "reference_2020_equivalence_sha256");
      if (!eq || (strcmp(eq, "not_checked") && strcmp(eq, "matched_at_publisher_precision") && strcmp(eq, "disagrees"))) return 0;
      if (!strcmp(eq, "not_checked") ? sha != NULL : !digest_string(sha)) return 0; }
    { const cJSON *cross = otc__jget(prov, "id_crosswalk"), *binding = otc__jget(prov, "reference_binding");
      if (!hashes(otc__jget(cross, "evidence_sha256")) || !hashes(otc__jget(binding, "evidence_sha256")) || !otc__jstr_is(otc__jstr_item(binding, "station_id"), otc__jstr(off, "reference_station_id"))) return 0; }
    text = otc__jstr(prov, "raw_values_json");
    if (!text) return 0;
    raw = otc__json_parse(text, strlen(text));
    valid = cJSON_IsObject(raw);
    cJSON_Delete(raw);
    return valid;
}

size_t otc_offsets_qc_flag_count(const otc_offsets_t *offsets)
{
    return offsets && offsets->struct_size >= sizeof *offsets ? offsets->qc_flags_count : 0;
}
otc_status otc_offsets_qc_flag_at(const otc_offsets_t *offsets, size_t index, const otc_qc_flag **out)
{
    if (out) *out = NULL;
    if (!out || !offsets || offsets->struct_size < sizeof *offsets || index >= offsets->qc_flags_count) return OTC_E_INVALID_ARGUMENT;
    *out = &offsets->qc_flags[index]; return OTC_OK;
}
