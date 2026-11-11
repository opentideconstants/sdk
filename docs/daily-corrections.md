# Daily astronomy corrections

A water-level constant set can specify `astronomy_correction` as
`source_daily_utc_noon`. The SDK uses this value to select daily corrections
for that set. The convention uses `v0_model` `schureman_tcd` and
`nodal_handling` `f_u_at_prediction`. The convention identifies its annual
astronomy table with `astro_table_id` and can bind it with `tables_sha256`.
The `constituent_table_version` identifies the constituent table.

The calculation starts with each constituent's annual factor `f` and argument
`v0u_deg` from the selected astronomy table. It uses the constant set's
`amplitude_m`, `phase_deg`, and `speed_deg_per_hour`. For each UTC calendar day,
it evaluates the daily corrections at noon UTC. It also evaluates them at the
midpoint of the year.

It scales the annual amplitude by the ratio of the daily
and annual-midpoint factors. It adjusts the annual argument by the change in
phase correction and the applicable lunar-perigee term. The corrected terms
produce the water-level curve and its events. A day boundary can therefore
change the correction. Daily astronomy is not supported for current predictions.
A constituent without a daily correction is unsupported.

## Mathematical conventions and limits

For ALP1, BET1, EPS2, OQ2, TAU1, ETA2, H1, and H2, the satellite sums use
second-degree terms only. They omit third-degree satellites where present.
This is an approximation, not a full Foreman satellite model or a fixed-latitude
model. No accuracy bound for the omission is established. Foreman describes
satellite contributions and latitude factors in [sections 2.1.3 and 2.3.2 and
Appendix 7.1](https://ccrm.vims.edu/yinglong/TMP/heights2004.pdf), printed pages
16, 25–27, and 43–45. The eight truncated sums are a model choice, not a set of
formulas published as such in that manual.

SO1 uses the astronomical convention in [Schureman SP98](https://tidesandcurrents.noaa.gov/publications/SpecialPubNo98.pdf),
Table 2, printed page 164, row A30, and equation 76 on page 25. NO1 uses the
compound N2−O1 convention. [Woodworth 2019, section 3](https://os.copernicus.org/articles/15/431/2019/os-15-431-2019.html)
describes this interaction and its competition with an astronomical line.
Schureman section 140, printed page 47, gives the compound factor rule.
A fitted constant's physical mixture is unknown. The convention alone does not
establish that a measured constituent has a single physical origin.

Many factors and phase corrections have mathematical references in Schureman
SP98, Table 2, printed pages 164–166, and its cited equations. These references
do not establish an accuracy bound, runtime equivalence to another engine, or
agreement with a full satellite model.
