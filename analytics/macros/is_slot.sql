{% macro is_slot(x, y) %}
    CASE
        WHEN {{ x }} BETWEEN 69 AND 89 AND abs({{ y }}) <= 22 THEN true
        ELSE false
    END
{%- endmacro %}