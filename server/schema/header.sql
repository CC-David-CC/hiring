BEGIN;
CREATE SCHEMA webos_hiring;
CREATE FUNCTION webos_hiring.shape(v jsonb, arrays text[], objects text[]) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
DECLARE fields jsonb; k text; value jsonb; kind text;
BEGIN
    IF jsonb_typeof(v)<>'object' THEN RAISE EXCEPTION 'Expected a Hiring record' USING ERRCODE='22023'; END IF;
    fields:=v;
    FOR k,value IN SELECT * FROM jsonb_each(v) LOOP
        kind:=jsonb_typeof(value);
        IF kind='null' THEN CONTINUE; END IF;
        IF k=ANY(arrays) AND kind='array' THEN fields:=jsonb_set(fields,ARRAY[k],'[]');
        ELSIF k=ANY(objects) AND kind='object' THEN fields:=jsonb_set(fields,ARRAY[k],'{}');
        ELSIF k=ANY(arrays) OR k=ANY(objects) OR kind IN ('array','object') THEN
            RAISE EXCEPTION 'Invalid Hiring field %',k USING ERRCODE='22023';
        END IF;
    END LOOP;
    RETURN fields;
END;
$$;
CREATE FUNCTION webos_hiring.business_day(v text) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT SET search_path=pg_catalog AS $$
    SELECT v ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' AND pg_input_is_valid(v,'date')
$$;
CREATE FUNCTION webos_hiring.pay(amount jsonb, currency text, positive boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET extra_float_digits=3 AS $$
    SELECT CASE WHEN amount IS NULL OR amount='null' THEN NOT positive
        WHEN jsonb_typeof(amount)<>'number' OR currency IS NULL OR
             currency NOT IN ('USD','EUR','GBP','CAD','AUD','CHF','SEK','INR','JPY') THEN false
        ELSE (amount::numeric>0 OR NOT positive AND amount::numeric=0)
          AND amount::numeric=(amount::numeric::double precision)::text::numeric
          AND amount::numeric=trunc(amount::numeric,CASE WHEN currency='JPY' THEN 0 ELSE 2 END)
          AND abs(amount::numeric)*CASE WHEN currency='JPY' THEN 1 ELSE 100 END <= 9007199254740991 END
$$;
CREATE TABLE webos_hiring.snapshot (
    row_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    subject text NOT NULL, item uuid NOT NULL, ordinal bigint NOT NULL,
    header jsonb NOT NULL, data_shape jsonb NOT NULL, has_files boolean NOT NULL,
    UNIQUE(subject,item,ordinal), FOREIGN KEY(subject,item,ordinal) REFERENCES webos_files.revision
);
CREATE FUNCTION webos_hiring.interval_valid(v jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    SELECT CASE WHEN (v->>'start') ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$'
                 AND (v->>'end') ~ '^([01]?[0-9]|2[0-3]):[0-5][0-9]$'
            THEN webos_hiring.business_day(v->>'date') AND (v->>'end')::time > (v->>'start')::time
            ELSE false END
$$;
