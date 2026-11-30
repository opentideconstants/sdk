/* Synthetic event and datum cases, also available in tests/noaa-events-datum.json.
 * Keep the input here so the standalone C source archive can run this test. */
#include "otc_test.h"
#include "otc_cjson_rename.h"
#include "cJSON.h"
#include <math.h>

static const char *const meta_chunks[] = {
    "{\"astro_tables\":[{\"astro_table_id\":\"otc-test-predict-a\",\"constituents\":{\"K1\":{\"f\":[1.064,1.0468,1.0296,1.0124,0.9952,0.978,0.9608,0.9436,0.9264,0.9308,0.948,0.9651,0.9823,0.9995,1.0167,1.0339,1.0511,1.0683,1.0745,1.0573,1.0401,1.0229,1.0057,0.9885,0.9713,0.9541,0.9369,0.9203,0.9375,0.9547,0.9719],\"speed_deg_per_hour\":15.0410686,\"v0u_deg\":[15.0,15.96,15.94,15.91,15.77,16.3,15.85,15.39,14.94,15.47,20.02,15.51,20.06,20.59,20.55,20.53,20.51,21.47,21.44,21.42,21.4,22.36,22.33,22.02,21.57,22.1,21.65,21.19,20.74,21.27,20.82]},\"M2\":{\"f\":[1.0,1.0064,1.0129,1.0193,1.0258,1.0278,1.0213,1.0149,1.0084,1.002,0.9955,0.9891,0.9826,1.0062,1.0003,1.0067,1.0132,1.0196,1.0261,1.0325,1.039,1.0454,1.0519,1.0583,1.0552,1.0488,1.0423,1.0359,1.0295,1.023,1.0166],\"speed_deg_per_hour\":28.9841042,\"v0u_deg\":[120.0,196.48,297.34,38.2,139.06,215.54,316.4,57.26,158.12,234.6,335.31,75.95,173.6,249.86,350.51,91.15,191.8,268.06,8.71,109.44,210.3,286.78,27.64,128.5,229.36,305.84,46.7,147.56,248.4,324.66,65.31]},\"M4\":{\"f\"",
    ":[1.0,1.0129,1.0258,1.0387,1.0516,1.0555,1.0426,1.0297,1.0168,1.0039,0.991,0.9781,0.9652,0.9523,0.9405,0.9534,0.9663,0.9792,0.9921,1.005,1.0179,1.0308,1.0437,1.0566,1.0505,1.0376,1.0247,1.0118,0.9989,0.986,0.9731],\"speed_deg_per_hour\":57.9682084,\"v0u_deg\":[240.0,32.96,234.68,76.4,278.12,71.08,272.8,114.52,316.24,109.2,310.62,151.91,353.2,145.73,347.02,188.31,29.6,182.13,23.42,224.87,66.6,219.55,61.27,262.99,104.71,257.67,99.39,301.11,142.8,295.32,136.62]},\"M6\":{\"f\":[1.0,1.0193,1.0387,1.058,1.0774,1.0833,1.0639,1.0446,1.0252,1.0059,0.9866,0.9672,0.9479,0.9285,0.9108,0.9302,0.9495,0.9689,0.9882,1.0075,1.0269,1.0462,1.0656,1.0849,1.0757,1.0564,1.037,1.0177,0.9984,0.979,0.9597],\"speed_deg_per_hour\":86.9523126,\"v0u_deg\":[300.0,169.44,112.02,54.6,357.18,226.61,169.2,111.78,54.36,283.79,225.93,167.86,109.8,338.59,280.53,222.46,164.4,33.19,335.12,277.31,219.89,89.33,31.91,334.49,277.07,146.51,89.09,31.67,334.2,202.99,144.92]},\"MN4\":{\"f\":[1.024,1.0369,1.0498,1.0573,1.0444,1.0315,1.0186,1.0057,0",
    ".9928,0.9799,0.967,0.9541,0.9412,0.9517,0.9645,0.9774,0.9903,1.0032,1.0161,1.029,1.0419,1.0548,1.0523,1.0394,1.0265,1.0136,1.0007,0.9878,0.9749,0.962,0.9491],\"speed_deg_per_hour\":57.4238337,\"v0u_deg\":[330.0,21.17,134.17,247.17,0.16,51.33,164.33,277.33,30.09,80.83,193.4,305.97,58.54,109.28,221.84,334.41,86.98,137.83,250.83,3.82,116.82,167.99,280.99,33.99,146.99,198.16,311.16,63.75,176.32,227.06,339.62]},\"N2\":{\"f\":[1.012,1.0184,1.0249,1.0287,1.0222,1.0158,1.0093,1.0029,0.9964,0.99,0.9835,0.9771,0.9706,0.9758,0.9823,0.9887,0.9952,1.0016,1.0081,1.0145,1.021,1.0274,1.0261,1.0197,1.0132,1.0068,1.0003,0.9939,0.9875,0.981,0.9746],\"speed_deg_per_hour\":28.4397295,\"v0u_deg\":[210.0,184.69,196.83,208.97,221.11,195.8,207.93,220.07,232.09,206.57,218.49,230.41,242.34,216.81,228.74,240.66,252.58,227.11,239.25,251.39,263.53,238.22,250.35,262.49,274.63,249.32,261.46,273.39,285.32,259.79,271.72]},\"O1\":{\"f\":[1.096,1.0702,1.0444,1.0186,0.9928,0.967,0.9412,0.9155,0.8897,0.8961,0.9219,0.9477,0.9735,0.9993,1.0",
    "251,1.0509,1.0767,1.1025,1.1117,1.0859,1.0601,1.0344,1.0086,0.9828,0.957,0.9312,0.9054,0.8804,0.9062,0.932,0.9578],\"speed_deg_per_hour\":13.9430356,\"v0u_deg\":[270.0,345.84,87.05,188.25,289.34,4.75,105.53,206.3,307.08,22.49,128.27,224.99,330.77,46.18,147.38,248.58,349.79,65.63,166.84,268.04,9.25,85.09,186.3,287.22,27.99,103.4,204.18,304.96,45.73,121.14,221.92]},\"S2\":{\"f\":[1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0],\"speed_deg_per_hour\":30.0,\"v0u_deg\":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0]},\"XRA\":{\"f\":[1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0],\"speed_deg_per_hour\":1800.0,\"v0u_deg\":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0]},\"XRB\":{\"f\":[1.0,1.0,1.0,1.0,1.0,1.0,1",
    ".0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0],\"speed_deg_per_hour\":4580.0,\"v0u_deg\":[0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0]},\"XRC\":{\"f\":[1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0],\"speed_deg_per_hour\":690.0,\"v0u_deg\":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0]},\"XRD\":{\"f\":[1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0],\"speed_deg_per_hour\":64800.0,\"v0u_deg\":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0]},\"XRE\":{\"f\":[1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1",
    ".0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0],\"speed_deg_per_hour\":900000.0,\"v0u_deg\":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0]},\"XRF\":{\"f\":[1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0],\"speed_deg_per_hour\":1000000.0,\"v0u_deg\":[0.0,0.0,120.0,240.0,0.0,0.0,120.0,240.0,0.0,0.0,120.0,240.0,0.0,0.0,120.0,240.0,0.0,0.0,120.0,240.0,0.0,0.0,120.0,240.0,0.0,0.0,120.0,240.0,0.0,0.0,120.0]},\"XRG\":{\"f\":[1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0],\"speed_deg_per_hour\":740000.0,\"v0u_deg\":[0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0,120.0,0.0,0.0,240.0]}},\"first_year\":2000,\"generator\":\"synthetic test values (not congen output)\",\"last_year\":2030,\"tables_sha256\":\"5b57a74b08d8e5b58fb",
    "612f2763abb78cb1d26bd94602ce2b74b627c57da18aa\",\"v0_model\":\"schureman_tcd\"},{\"astro_table_id\":\"otc-test-predict-b\",\"constituents\":{\"K1\":{\"f\":[1.0401,1.0229,1.0057,0.9885,0.9713,0.9541,0.9369,0.9203,0.9375,0.9547,0.9719,0.989,1.0062,1.0234,1.0406,1.0578,1.075,1.0678,1.0506,1.0334,1.0162,0.999,0.9818,0.9646,0.9474,0.9302,0.927,0.9442,0.9614,0.9786,0.9958,1.0129,1.0301,1.0473,1.0645,1.0783,1.0611,1.0439,1.0267,1.0095,0.9923,0.9751,0.9579,0.9407,0.9235,0.9337,0.9509,0.9681,0.9853,1.0025,1.0197,1.0368,1.054,1.0712,1.0716,1.0544,1.0372,1.02,1.0028,0.9856,0.9684,0.9512,0.934,0.9232,0.9404,0.9576,0.9748,0.992,1.0092,1.0264,1.0436,1.0608,1.0779,1.0649,1.0477,1.0305,1.0133,0.9961,0.9789,0.9617,0.9445],\"speed_deg_per_hour\":15.0410686,\"v0u_deg\":[300.0,300.96,300.94,300.63,300.17,300.7,300.25,299.8,299.34,299.87,299.42,298.97,298.67,299.63,299.6,299.58,299.56,300.52,300.49,300.47,300.45,301.38,300.93,300.47,300.02,300.55,300.1,299.64,299.19,299.72,299.27,299.14,299.11,300.07,300.05,300.03,300.0,300.",
    "96,300.94,300.92,300.7,301.23,300.78,300.32,299.87,300.4,299.95,299.49,299.04,299.63,299.61,299.58,299.56,300.52,300.5,300.47,300.45,301.41,301.39,301.0,300.55,301.08,300.62,300.17,299.72,300.25,299.79,299.34,299.12,300.08,300.05,300.03,300.0,300.97,300.94,300.92,300.89,301.76,301.3,300.85,300.4]},\"M2\":{\"f\":[1.009,1.0154,1.0219,1.0283,1.0252,1.0188,1.0123,1.0059,0.9995,0.993,0.9866,0.9801,0.9737,0.9728,0.9792,0.9857,0.9921,0.9986,1.005,1.0115,1.0179,1.0244,1.0292,1.0227,1.0163,1.0098,1.0034,0.9969,0.9905,0.984,0.9776,0.9711,0.9753,0.9818,0.9882,0.9946,1.0011,1.0075,1.014,1.0204,1.0269,1.0267,1.0202,1.0138,1.0073,1.0009,0.9944,0.988,0.9815,0.9751,0.9714,0.9778,0.9843,0.9907,0.9972,1.0036,1.0101,1.0165,1.023,1.0294,1.0241,1.0177,1.0113,1.0048,0.9984,0.9919,0.9855,0.979,0.9726,0.9739,0.9803,0.9868,0.9932,0.9997,1.0061,1.0126,1.019,1.0255,1.0281,1.0216,1.0152],\"speed_deg_per_hour\":28.9841042,\"v0u_deg\":[75.0,151.48,252.34,353.2,94.06,170.54,271.4,12.26,113.1,189.36,290.01,30.66,131.3,207.56",
    ",308.21,48.86,149.5,225.76,326.58,67.44,168.3,244.78,345.64,86.5,187.36,263.84,4.7,105.45,206.1,282.36,23.01,123.65,224.3,300.56,41.21,141.85,242.54,319.01,59.87,160.74,261.6,338.07,78.93,179.79,280.65,357.13,97.81,198.45,299.1,15.36,116.01,216.65,317.3,33.56,134.21,234.97,335.83,52.31,153.17,254.03,354.89,71.37,172.23,273.09,13.9,90.16,190.81,291.45,32.1,108.36,209.01,309.65,50.3,126.56,227.41,328.27,69.13,145.61,246.47,347.33,88.19]}},\"first_year\":2020,\"generator\":\"synthetic test values (not congen output)\",\"last_year\":2100,\"tables_sha256\":\"e7d64164252e8d7670cdcca6f8771cfc74cbbaa236aa296453d960ff79e1adf4\",\"v0_model\":\"schureman_tcd\"}],\"constituents\":[{\"constituent_table_version\":\"otc-test-predict-1\",\"doodson\":\"165 555\",\"name\":\"K1\",\"speed_deg_per_hour\":15.0410686},{\"constituent_table_version\":\"otc-test-predict-1\",\"doodson\":\"255 555\",\"name\":\"M2\",\"speed_deg_per_hour\":28.9841042},{\"constituent_table_version\":\"otc-test-predict-1\",\"doodson\":\"455 555\",\"name\":\"M4\",\"speed_deg_per_hour\":57.9682",
    "084},{\"constituent_table_version\":\"otc-test-predict-1\",\"doodson\":\"655 555\",\"name\":\"M6\",\"speed_deg_per_hour\":86.9523126},{\"constituent_table_version\":\"otc-test-predict-1\",\"doodson\":\"445 655\",\"name\":\"MN4\",\"speed_deg_per_hour\":57.4238337},{\"constituent_table_version\":\"otc-test-predict-1\",\"doodson\":\"245 655\",\"name\":\"N2\",\"speed_deg_per_hour\":28.4397295},{\"constituent_table_version\":\"otc-test-predict-1\",\"doodson\":\"145 555\",\"name\":\"O1\",\"speed_deg_per_hour\":13.9430356},{\"constituent_table_version\":\"otc-test-predict-1\",\"doodson\":\"273 555\",\"name\":\"S2\",\"speed_deg_per_hour\":30.0},{\"constituent_table_version\":\"otc-test-predict-1\",\"name\":\"XRA\",\"speed_deg_per_hour\":1800.0},{\"constituent_table_version\":\"otc-test-predict-1\",\"name\":\"XRB\",\"speed_deg_per_hour\":4580.0},{\"constituent_table_version\":\"otc-test-predict-1\",\"name\":\"XRC\",\"speed_deg_per_hour\":690.0},{\"constituent_table_version\":\"otc-test-predict-1\",\"name\":\"XRD\",\"speed_deg_per_hour\":64800.0},{\"constituent_table_version\":\"otc-test-predict-1\",\"name\":",
    "\"XRE\",\"speed_deg_per_hour\":900000.0},{\"constituent_table_version\":\"otc-test-predict-1\",\"name\":\"XRF\",\"speed_deg_per_hour\":1000000.0},{\"constituent_table_version\":\"otc-test-predict-1\",\"name\":\"XRG\",\"speed_deg_per_hour\":740000.0}],\"conventions\":[{\"astro_table_id\":\"otc-test-predict-a\",\"constituent_table_version\":\"otc-test-predict-1\",\"convention_id\":\"predict-greenwich-v1\",\"nodal_handling\":\"f_u_at_prediction\",\"phase_reference\":\"greenwich_utc\",\"tables_sha256\":\"5b57a74b08d8e5b58fb612f2763abb78cb1d26bd94602ce2b74b627c57da18aa\",\"v0_model\":\"schureman_tcd\"},{\"astro_table_id\":\"otc-test-predict-a\",\"constituent_table_version\":\"otc-test-predict-1\",\"convention_id\":\"predict-local-utc1-v1\",\"nodal_handling\":\"f_u_at_prediction\",\"phase_reference\":\"local\",\"utc_offset_hours\":1,\"v0_model\":\"schureman_tcd\"},{\"astro_table_id\":\"otc-test-predict-a\",\"constituent_table_version\":\"otc-test-predict-1\",\"convention_id\":\"predict-tamura-v1\",\"nodal_handling\":\"f_u_at_prediction\",\"phase_reference\":\"greenwich_utc\",\"v0_model\":\"ta",
    "mura_iho2006\"},{\"astro_table_id\":\"otc-test-predict-b\",\"constituent_table_version\":\"otc-test-predict-1\",\"convention_id\":\"predict-large-v1\",\"nodal_handling\":\"f_u_at_prediction\",\"phase_reference\":\"greenwich_utc\",\"tables_sha256\":\"e7d64164252e8d7670cdcca6f8771cfc74cbbaa236aa296453d960ff79e1adf4\",\"v0_model\":\"schureman_tcd\"}],\"format_version\":\"1.0\",\"licences\":[{\"attribution\":\"Synthetic test data in the style of a public-domain US agency.\",\"commercial_use\":true,\"licence_id\":\"noaa\",\"provider\":\"Example Ocean Service\",\"spdx\":\"LicenseRef-PublicDomain-USGov\"},{\"attribution\":\"Synthetic test data, Example Mapping Authority.\",\"commercial_use\":true,\"licence_id\":\"kartverket\",\"provider\":\"Example Mapping Authority\",\"spdx\":\"CC-BY-4.0\"},{\"attribution\":\"Contains synthetic test data in the style of GESLA-4.\",\"commercial_use\":true,\"licence_id\":\"gesla-derived\",\"provider\":\"Example Gauge Agency via GESLA\",\"spdx\":\"CC-BY-4.0\"}],\"release\":{\"concept_doi\":null,\"created\":\"2099-12-31T00:00:00Z\",\"datestamp\":\"20991231.7\",",
    "\"fit_min_good_hours\":360,\"min_reader_version\":\"1.0\",\"source_versions\":{\"gesla\":\"4.1\",\"kartverket\":\"20991231\",\"noaa\":\"20991231\"}},\"test_fixture\":{\"description\":\"Synthetic public test data derived from the tracked prediction fixture; no real station measurements.\",\"basis\":\"fixtures/predict/OTC_20991231.7.json\"}}",
};
static const char *const station_chunks[] = {
    "{\"constant_sets\":[{\"constituents\":[{\"amplitude_m\":0.9,\"name\":\"M2\",\"phase_deg\":101.25,\"speed_deg_per_hour\":28.98410428},{\"amplitude_m\":0.25,\"name\":\"S2\",\"phase_deg\":130.5,\"speed_deg_per_hour\":30.0},{\"amplitude_m\":0.18,\"name\":\"N2\",\"phase_deg\":85.0,\"speed_deg_per_hour\":28.4397295},{\"amplitude_m\":0.35,\"name\":\"K1\",\"phase_deg\":210.75,\"speed_deg_per_hour\":15.0410686},{\"amplitude_m\":0.25,\"name\":\"O1\",\"phase_deg\":195.0,\"speed_deg_per_hour\":13.9430356},{\"amplitude_m\":0.04,\"name\":\"M4\",\"phase_deg\":20.0,\"speed_deg_per_hour\":57.9682084}],\"convention_id\":\"predict-greenwich-v1\",\"datum\":{\"basis\":{\"lat\":{\"kind\":\"published\",\"method\":\"source\"},\"mhhw\":{\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"kind\":\"published\",\"method\":\"source\"},\"mhw\":{\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"kind\":\"published\",\"method\":\"source\"},\"mllw\":{\"control\":{\"source_id\":\"9990001\"},\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"kind\":\"publish",
    "ed\",\"method\":\"source\",\"uncertainty_basis\":\"source\",\"uncertainty_m\":0.01},\"mlw\":{\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"kind\":\"published\",\"method\":\"source\"},\"msl\":{\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"kind\":\"published\",\"method\":\"source\"},\"mtl\":{\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"kind\":\"published\",\"method\":\"source\"},\"otc_lat\":{\"epoch\":{\"end\":\"2038-12-31\",\"name\":\"OTC LAT 2020-2038\",\"start\":\"2020-01-01\"},\"kind\":\"computed\",\"method\":\"harmonic_extremes\",\"uncertainty_basis\":\"calibrated\",\"uncertainty_m\":0.02}},\"chart_datum\":\"mllw\",\"msl_offset_m\":1.12,\"named\":{\"lat\":-0.38,\"mhhw\":2.31,\"mhw\":2.05,\"mllw\":0.0,\"mlw\":0.15,\"msl\":1.12,\"mtl\":1.1,\"otc_lat\":-0.41},\"zero\":\"chart_datum\",\"zero_name\":\"MLLW\"},\"licence_id\":\"noaa\",\"provenance\":{\"adapter_version\":\"0.0.0-test\",\"build\":{\"build_commit\":\"0123456\"}},\"qc_status\":\"ok\",\"quantity\":\"water_level\",\"set_id\":\"OTC-P-0001/noaa\",\"source\":\"noaa\",\"source",
    "_record_id\":\"noaa:P-0001\",\"source_type\":\"official\",\"source_version\":\"20991231\"},{\"constituents\":[{\"amplitude_m\":0.88,\"name\":\"M2\",\"phase_deg\":102.0,\"speed_deg_per_hour\":28.9841042},{\"amplitude_m\":0.34,\"name\":\"K1\",\"phase_deg\":211.5,\"speed_deg_per_hour\":15.0410686}],\"convention_id\":\"predict-greenwich-v1\",\"datum\":{\"msl_offset_m\":3.4,\"zero\":\"gauge_zero\"},\"licence_id\":\"gesla-derived\",\"provenance\":{\"adapter_version\":\"0.0.0-test\",\"build\":{\"build_commit\":\"0123456\"}},\"qc_status\":\"ok\",\"quantity\":\"water_level\",\"record_span\":{\"end\":\"2098-12-31T23:00:00Z\",\"good_hours\":70000.0,\"start\":\"2090-01-01T00:00:00Z\"},\"set_id\":\"OTC-P-0001/gesla-fit\",\"source\":\"gesla-fit\",\"source_record_id\":\"gesla-fit:P-0001\",\"source_type\":\"gauge\",\"source_version\":\"20991231\",\"time_base\":{\"code\":\"verified\",\"decided_build_commit\":\"0123456\",\"decided_in\":\"20991231\",\"declared\":\"utc_instant\",\"evidence\":[{\"comparator_id\":\"noaa:9900001\",\"comparator_kind\":\"official_constants\",\"detail\":\"M2 phase lag against the official constants\",\"distan",
    "ce_km\":0.0,\"lag_min\":0.5}],\"published\":\"utc_instant\",\"reason\":\"test: time base verified\"}}],\"country\":\"USA\",\"lat\":20.01,\"lon\":-70.0,\"name\":\"Prediction Basic\",\"recommended_set_id\":\"OTC-P-0001/noaa\",\"station_id\":\"OTC-P-0001\",\"status\":\"active\",\"timezone\":\"America/New_York\",\"type\":\"reference\"}\n{\"constant_sets\":[{\"constituents\":[{\"amplitude_m\":0.9,\"name\":\"M2\",\"phase_deg\":101.25,\"speed_deg_per_hour\":28.98410428},{\"amplitude_m\":0.25,\"name\":\"S2\",\"phase_deg\":130.5,\"speed_deg_per_hour\":30.0},{\"amplitude_m\":0.18,\"name\":\"N2\",\"phase_deg\":85.0,\"speed_deg_per_hour\":28.4397295},{\"amplitude_m\":0.35,\"name\":\"K1\",\"phase_deg\":210.75,\"speed_deg_per_hour\":15.0410686},{\"amplitude_m\":0.25,\"name\":\"O1\",\"phase_deg\":195.0,\"speed_deg_per_hour\":13.9430356},{\"amplitude_m\":0.04,\"name\":\"M4\",\"phase_deg\":20.0,\"speed_deg_per_hour\":57.9682084}],\"convention_id\":\"predict-greenwich-v1\",\"datum\":{\"zero\":\"harmonic_mean\",\"named\":{},\"basis\":{}},\"licence_id\":\"noaa\",\"provenance\":{\"adapter_version\":\"0.0.0-test\",\"build\":{\"build_commit",
    "\":\"0123456\"}},\"qc_status\":\"flagged\",\"quantity\":\"water_level\",\"set_id\":\"OTC-P-0035/fes2022\",\"source\":\"fes2022\",\"source_record_id\":\"fes2022:P-0035\",\"source_type\":\"model\",\"source_version\":\"20991231\",\"qc_flags\":[{\"flag\":\"fallback:reliability_withheld\",\"reason\":\"Synthetic test fixture fallback\"}],\"fallback\":{\"reason\":\"reliability_withheld\"}}],\"country\":\"USA\",\"lat\":20.35,\"lon\":-70.0,\"name\":\"Folded Ratio\",\"recommended_set_id\":\"OTC-P-0035/fes2022\",\"station_id\":\"OTC-P-0035\",\"status\":\"active\",\"subordinate_offsets\":{\"datum\":{\"basis\":{\"mhhw\":{\"kind\":\"published\",\"method\":\"source\"},\"mhw\":{\"kind\":\"published\",\"method\":\"source\"},\"mllw\":{\"kind\":\"published\",\"method\":\"source\"},\"msl\":{\"kind\":\"published\",\"method\":\"source\"}},\"chart_datum\":\"mllw\",\"named\":{\"mhhw\":1.9,\"mhw\":1.7,\"mllw\":0.0,\"msl\":0.95}},\"height_adjusted_type\":\"R\",\"height_offset_high\":0.9,\"height_offset_low\":0.9,\"licence_id\":\"noaa\",\"reference_station_id\":\"OTC-P-0001\",\"time_offset_high_min\":37,\"time_offset_low_min\":37},\"timezone\":\"America/New_York\"",
    ",\"type\":\"subordinate\",\"recommended_is_fallback\":true,\"source_records\":[{\"source\":\"noaa\",\"source_record_id\":\"noaa:P-0035\",\"source_version\":\"20991231\",\"licence_id\":\"noaa\",\"role\":\"metadata\",\"disposition\":\"metadata_only\",\"published_set_ids\":[],\"provenance\":{\"adapter_version\":\"0.0.0-test\",\"description\":\"Synthetic public test fixture\",\"input_sha256\":[],\"inventory_sha256\":\"synthetic-test-fixture\"},\"retained_datums\":[{\"kind\":\"published\",\"units\":\"m\",\"values\":{\"lat\":-0.38,\"mhhw\":2.31,\"mhw\":2.05,\"mllw\":0.0,\"mlw\":0.15,\"msl\":1.12,\"mtl\":1.1,\"otc_lat\":-0.41},\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"frame\":\"synthetic_station_datum\",\"basis\":{\"method\":\"synthetic_test_fixture\"},\"restrictions\":[\"Synthetic test restriction\"],\"qualifications\":[\"Synthetic fixture; no observed station values\"]},{\"kind\":\"published\",\"units\":\"hours\",\"values\":{\"hwi\":2.0}},{\"kind\":\"published\",\"units\":\"unknown\",\"values\":{\"datum\":3.0}},{\"kind\":\"published\",\"units\":\"hours\",\"values\":{\"hwi\":2.0}}],\"orig",
    "inal_metadata\":{\"DATUM INFORMATION\":\"Synthetic Station Datum\",\"harmonic_models_json\":\"[{\\\"datum\\\":{\\\"basis\\\":{\\\"lat\\\":{\\\"kind\\\":\\\"published\\\",\\\"method\\\":\\\"source\\\"},\\\"mhhw\\\":{\\\"epoch\\\":{\\\"end\\\":\\\"2001-12-31\\\",\\\"name\\\":\\\"NTDE 1983-2001\\\",\\\"start\\\":\\\"1983-01-01\\\"},\\\"kind\\\":\\\"published\\\",\\\"method\\\":\\\"source\\\"},\\\"mhw\\\":{\\\"epoch\\\":{\\\"end\\\":\\\"2001-12-31\\\",\\\"name\\\":\\\"NTDE 1983-2001\\\",\\\"start\\\":\\\"1983-01-01\\\"},\\\"kind\\\":\\\"published\\\",\\\"method\\\":\\\"source\\\"},\\\"mllw\\\":{\\\"control\\\":{\\\"source_id\\\":\\\"9990001\\\"},\\\"epoch\\\":{\\\"end\\\":\\\"2001-12-31\\\",\\\"name\\\":\\\"NTDE 1983-2001\\\",\\\"start\\\":\\\"1983-01-01\\\"},\\\"kind\\\":\\\"published\\\",\\\"method\\\":\\\"source\\\",\\\"uncertainty_basis\\\":\\\"source\\\",\\\"uncertainty_m\\\":0.01},\\\"mlw\\\":{\\\"epoch\\\":{\\\"end\\\":\\\"2001-12-31\\\",\\\"name\\\":\\\"NTDE 1983-2001\\\",\\\"start\\\":\\\"1983-01-01\\\"},\\\"kind\\\":\\\"published\\\",\\\"method\\\":\\\"source\\\"},\\\"msl\\\":{\\\"epoch\\\":{\\\"end\\\":\\\"2001-12-31\\\",\\\"name\\\":\\\"NTDE 1983-2001\\\",\\\"start\\\":\\\"1983-01-01\\\"},\\\"kind\\\":\\\"published\\\",\\\"method\\\":\\\"source\\\"},\\\"mtl\\\":{\\\"epoch\\\":{\\\"",
    "end\\\":\\\"2001-12-31\\\",\\\"name\\\":\\\"NTDE 1983-2001\\\",\\\"start\\\":\\\"1983-01-01\\\"},\\\"kind\\\":\\\"published\\\",\\\"method\\\":\\\"source\\\"},\\\"otc_lat\\\":{\\\"epoch\\\":{\\\"end\\\":\\\"2038-12-31\\\",\\\"name\\\":\\\"OTC LAT 2020-2038\\\",\\\"start\\\":\\\"2020-01-01\\\"},\\\"kind\\\":\\\"computed\\\",\\\"method\\\":\\\"harmonic_extremes\\\",\\\"uncertainty_basis\\\":\\\"calibrated\\\",\\\"uncertainty_m\\\":0.02}},\\\"chart_datum\\\":\\\"mllw\\\",\\\"msl_offset_m\\\":1.12,\\\"named\\\":{\\\"lat\\\":-0.38,\\\"mhhw\\\":2.31,\\\"mhw\\\":2.05,\\\"mllw\\\":0.0,\\\"mlw\\\":0.15,\\\"msl\\\":1.12,\\\"mtl\\\":1.1,\\\"otc_lat\\\":-0.41},\\\"zero\\\":\\\"chart_datum\\\",\\\"zero_name\\\":\\\"MLLW\\\"}}]\"}}],\"subordinate_offset_alternatives\":[{\"offset_id\":\"OTC-P-0035/stored/alternative\",\"offsets\":{\"datum\":{\"basis\":{\"mhhw\":{\"kind\":\"published\",\"method\":\"source\"},\"mhw\":{\"kind\":\"published\",\"method\":\"source\"},\"mllw\":{\"kind\":\"published\",\"method\":\"source\"},\"msl\":{\"kind\":\"published\",\"method\":\"source\"}},\"chart_datum\":\"mllw\",\"named\":{\"mhhw\":1.9,\"mhw\":1.7,\"mllw\":0.0,\"msl\":0.95}},\"height_adjusted_type\":\"R\",\"height_offset_high\":0.9,\"height_offset_",
    "low\":0.9,\"licence_id\":\"noaa\",\"reference_station_id\":\"OTC-P-0001\",\"time_offset_high_min\":37,\"time_offset_low_min\":37,\"source\":\"noaa\",\"source_type\":\"official\",\"source_record_id\":\"noaa:P-0035\",\"source_version\":\"20991231\",\"provenance\":{\"adapter_version\":\"0.0.0-test\",\"description\":\"Synthetic public test fixture\"},\"qc_status\":\"flagged\",\"qc_flags\":[{\"flag\":\"synthetic_test_qualification\"}]}}]}\n{\"constant_sets\":[{\"constituents\":[{\"amplitude_m\":0.8,\"name\":\"M2\",\"phase_deg\":70.0,\"speed_deg_per_hour\":28.9841042},{\"amplitude_m\":0.2,\"name\":\"K1\",\"phase_deg\":150.0,\"speed_deg_per_hour\":15.0410686}],\"convention_id\":\"predict-greenwich-v1\",\"licence_id\":\"gesla-derived\",\"provenance\":{\"adapter_version\":\"0.0.0-test\",\"build\":{\"build_commit\":\"0123456\"}},\"qc_status\":\"ok\",\"quantity\":\"water_level\",\"record_span\":{\"end\":\"2098-12-31T23:00:00Z\",\"good_hours\":70000.0,\"start\":\"2090-01-01T00:00:00Z\"},\"set_id\":\"OTC-P-0042/gesla-fit\",\"source\":\"gesla-fit\",\"source_record_id\":\"gesla-fit:P-0042\",\"source_type\":\"gauge\",\"source_ver",
    "sion\":\"20991231\",\"time_base\":{\"code\":\"verified\",\"decided_build_commit\":\"0123456\",\"decided_in\":\"20991231\",\"declared\":\"utc_instant\",\"evidence\":[{\"comparator_id\":\"noaa:9900001\",\"comparator_kind\":\"official_constants\",\"detail\":\"M2 phase lag against the official constants\",\"distance_km\":0.0,\"lag_min\":0.5}],\"published\":\"utc_instant\",\"reason\":\"test: time base verified\"}},{\"constituents\":[],\"convention_id\":\"predict-greenwich-v1\",\"licence_id\":\"noaa\",\"no_constants_reason\":\"fit_unusable\",\"provenance\":{\"adapter_version\":\"0.0.0-test\",\"build\":{\"build_commit\":\"0123456\"}},\"qc_flags\":[{\"flag\":\"broken_record\",\"reason\":\"test: no usable constants\"}],\"qc_status\":\"no_constants\",\"quantity\":\"water_level\",\"record_issues\":[{\"issue\":\"spikes\",\"reason\":\"test: spikes\"}],\"set_id\":\"OTC-P-0042/noaa-a-noc\",\"source\":\"noaa\",\"source_record_id\":\"noaa:P-0042\",\"source_type\":\"official\",\"source_version\":\"20991231\"},{\"constituents\":[{\"amplitude_m\":0.81,\"name\":\"M2\",\"phase_deg\":71.0,\"speed_deg_per_hour\":28.9841042},{\"amplitude_m\":",
    "0.21,\"name\":\"K1\",\"phase_deg\":151.0,\"speed_deg_per_hour\":15.0410686}],\"convention_id\":\"predict-greenwich-v1\",\"datum\":{\"basis\":{\"mhw\":{\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"kind\":\"published\",\"method\":\"source\"},\"mllw\":{\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"kind\":\"published\",\"method\":\"source\"}},\"chart_datum\":\"mllw\",\"msl_offset_m\":0.95,\"named\":{\"mhw\":1.75,\"mllw\":0.0},\"zero\":\"chart_datum\",\"zero_name\":\"MLLW\"},\"licence_id\":\"noaa\",\"provenance\":{\"adapter_version\":\"0.0.0-test\",\"build\":{\"build_commit\":\"0123456\"}},\"qc_flags\":[{\"flag\":\"sibling_disagreement\",\"reason\":\"test: disagrees with a nearby station\"}],\"qc_status\":\"flagged\",\"quantity\":\"water_level\",\"set_id\":\"OTC-P-0042/noaa-b-flagged\",\"source\":\"noaa\",\"source_record_id\":\"noaa:P-0042\",\"source_type\":\"official\",\"source_version\":\"20991231\"},{\"constituents\":[{\"amplitude_m\":0.82,\"name\":\"M2\",\"phase_deg\":72.0,\"speed_deg_per_hour\":28.9841042},{\"amplitude_m\":0.22,\"name\":\"K1\",\"phase_",
    "deg\":152.0,\"speed_deg_per_hour\":15.0410686}],\"convention_id\":\"predict-greenwich-v1\",\"datum\":{\"basis\":{\"mhw\":{\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"kind\":\"published\",\"method\":\"source\"},\"mllw\":{\"epoch\":{\"end\":\"2001-12-31\",\"name\":\"NTDE 1983-2001\",\"start\":\"1983-01-01\"},\"kind\":\"published\",\"method\":\"source\"}},\"chart_datum\":\"mllw\",\"msl_offset_m\":0.97,\"named\":{\"mhw\":1.77,\"mllw\":0.0},\"zero\":\"chart_datum\",\"zero_name\":\"MLLW\"},\"licence_id\":\"noaa\",\"provenance\":{\"adapter_version\":\"0.0.0-test\",\"build\":{\"build_commit\":\"0123456\"}},\"qc_status\":\"ok\",\"quantity\":\"water_level\",\"set_id\":\"OTC-P-0042/noaa-c-ok\",\"source\":\"noaa\",\"source_record_id\":\"noaa:P-0042\",\"source_type\":\"official\",\"source_version\":\"20991231\"}],\"country\":\"USA\",\"lat\":20.42,\"lon\":-70.0,\"name\":\"Reference Order\",\"recommended_set_id\":\"OTC-P-0042/gesla-fit\",\"station_id\":\"OTC-P-0042\",\"status\":\"active\",\"timezone\":\"America/New_York\",\"type\":\"reference\"}\n",
};

static void write_chunks(const char *dir, const char *name, const char *const *chunks, size_t count)
{
    size_t i, size = 1, at = 0;
    char *text;
    for (i = 0; i < count; i++) size += strlen(chunks[i]);
    text = malloc(size);
    if (!text) exit(2);
    for (i = 0; i < count; i++) {
        size_t n = strlen(chunks[i]);
        memcpy(text + at, chunks[i], n); at += n;
    }
    text[at] = '\0';
    test_write(dir, name, text); free(text);
}

static void test_strict_prediction_fallback(const char *path)
{
    FILE *f = fopen(path, "rb"), *out;
    long length;
    char *text, *line, *next, *encoded;
    otc_open_options open_options;
    otc_predict_opts options;
    otc_release *release = NULL;
    otc_station_t *reference = NULL, *subordinate = NULL;
    otc_height_t height;
    otc_extreme_t events[16];
    int64_t when = INT64_C(1798804800);
    size_t count;
    otc_status first;
    CHECK(f != NULL);
    if (!f) return;
    fseek(f, 0, SEEK_END); length = ftell(f); rewind(f);
    text = malloc((size_t)length + 1);
    if (!text) exit(2);
    CHECK(fread(text, 1, (size_t)length, f) == (size_t)length);
    text[length] = '\0'; fclose(f);
    out = fopen(path, "wb");
    if (!out) exit(2);
    for (line = text; *line; line = next) {
        cJSON *station, *sets, *set, *fallback;
        const cJSON *id;
        next = strchr(line, '\n');
        if (next) *next++ = '\0'; else next = line + strlen(line);
        station = cJSON_Parse(line);
        if (!station) exit(2);
        id = cJSON_GetObjectItemCaseSensitive(station, "station_id");
        sets = cJSON_GetObjectItemCaseSensitive(station, "constant_sets");
        if (cJSON_IsString(id) && !strcmp(id->valuestring, "OTC-P-0001")) {
            set = cJSON_GetArrayItem(sets, 0);
            fallback = cJSON_CreateObject();
            cJSON_AddStringToObject(fallback, "reason", "licence_reading");
            cJSON_AddItemToObject(set, "fallback", fallback);
        } else if (cJSON_IsString(id) && !strcmp(id->valuestring, "OTC-P-0035")) {
            cJSON_ReplaceItemInObjectCaseSensitive(station, "constant_sets", cJSON_CreateArray());
            cJSON_ReplaceItemInObjectCaseSensitive(station, "recommended_set_id", cJSON_CreateNull());
        }
        encoded = cJSON_PrintUnformatted(station);
        if (!encoded) exit(2);
        fprintf(out, "%s\n", encoded); free(encoded); cJSON_Delete(station);
    }
    fclose(out); free(text);
    otc_open_options_init(&open_options); open_options.commercial_only = true;
    CHECK_STATUS(otc_open_file(path, &open_options, &release), OTC_OK);
    if (!release) return;
    CHECK_STATUS(otc_require_station(release, "OTC-P-0001", &reference), OTC_OK);
    CHECK_STATUS(otc_require_station(release, "OTC-P-0035", &subordinate), OTC_OK);
    otc_predict_opts_init(&options); options.set_id = "OTC-P-0001/noaa";
    first = otc_heights_at(release, reference, &options, &when, 1, &height);
    if (first == OTC_E_NOT_BUILT) {
        CHECK_STATUS(otc_extremes(release, reference, &options, when, when + 86400, events, 16, &count), OTC_E_NOT_BUILT);
        options.set_id = NULL;
        CHECK_STATUS(otc_heights_at(release, subordinate, &options, &when, 1, &height), OTC_E_NOT_BUILT);
        CHECK_STATUS(otc_extremes(release, subordinate, &options, when, when + 86400, events, 16, &count), OTC_E_NOT_BUILT);
    } else {
        CHECK_STATUS(first, OTC_E_INVALID_ARGUMENT);
        CHECK_STATUS(otc_extremes(release, reference, &options, when, when + 86400, events, 16, &count), OTC_E_INVALID_ARGUMENT);
        options.set_id = NULL;
        CHECK_STATUS(otc_heights_at(release, subordinate, &options, &when, 1, &height), OTC_E_REFERENCE_UNAVAILABLE);
        CHECK_STATUS(otc_extremes(release, subordinate, &options, when, when + 86400, events, 16, &count), OTC_E_REFERENCE_UNAVAILABLE);
    }
    otc_station_free(reference); otc_station_free(subordinate); otc_close(release);
}

static void test_strict_reference_choice(const char *dir, const char *path)
{
    char *meta_path = test_join(dir, "OTC_20991231.7.meta.json"), *text, *line, *next, *encoded;
    FILE *file = fopen(meta_path, "rb"), *out;
    long size;
    cJSON *meta, *licence;
    otc_open_options open_options;
    otc_predict_opts options;
    otc_prediction_info info;
    otc_release *release = NULL;
    otc_station_t *subordinate = NULL;
    otc_height_t height;
    otc_extreme_t events[16];
    int64_t when = INT64_C(1798804800);
    size_t count;
    otc_status first;
    if (!file) exit(2);
    fseek(file, 0, SEEK_END); size = ftell(file); rewind(file);
    text = malloc((size_t)size + 1); if (!text) exit(2);
    if (fread(text, 1, (size_t)size, file) != (size_t)size) exit(2);
    text[size] = '\0'; fclose(file); meta = cJSON_Parse(text); free(text);
    if (!meta) exit(2);
    licence = cJSON_Parse("{\"licence_id\":\"synthetic-nc\",\"commercial_use\":false,\"spdx\":\"LicenseRef-Test\",\"provider\":\"Test\",\"attribution\":\"Test\",\"restriction\":\"Test\",\"terms_url\":\"https://example.org\"}");
    cJSON_AddItemToArray(cJSON_GetObjectItemCaseSensitive(meta, "licences"), licence);
    encoded = cJSON_PrintUnformatted(meta); test_write(dir, "OTC_20991231.7.meta.json", encoded);
    free(encoded); cJSON_Delete(meta); free(meta_path);
    file = fopen(path, "rb"); if (!file) exit(2);
    fseek(file, 0, SEEK_END); size = ftell(file); rewind(file);
    text = malloc((size_t)size + 1); if (!text) exit(2);
    if (fread(text, 1, (size_t)size, file) != (size_t)size) exit(2);
    text[size] = '\0'; fclose(file); out = fopen(path, "wb"); if (!out) exit(2);
    for (line = text; *line; line = next) {
        cJSON *station, *sets, *set, *later;
        const cJSON *id;
        next = strchr(line, '\n'); if (next) *next++ = '\0'; else next = line + strlen(line);
        station = cJSON_Parse(line); if (!station) exit(2);
        id = cJSON_GetObjectItemCaseSensitive(station, "station_id");
        sets = cJSON_GetObjectItemCaseSensitive(station, "constant_sets");
        if (cJSON_IsString(id) && !strcmp(id->valuestring, "OTC-P-0001")) {
            set = cJSON_GetArrayItem(sets, 0); later = cJSON_Duplicate(set, 1);
            cJSON_ReplaceItemInObjectCaseSensitive(set, "licence_id", cJSON_CreateString("synthetic-nc"));
            cJSON_ReplaceItemInObjectCaseSensitive(later, "set_id", cJSON_CreateString("OTC-P-0001/noaa-z"));
            cJSON_AddItemToArray(sets, later);
            cJSON_ReplaceItemInObjectCaseSensitive(station, "recommended_set_id", cJSON_CreateString("OTC-P-0001/gesla-fit"));
        } else if (cJSON_IsString(id) && !strcmp(id->valuestring, "OTC-P-0035")) {
            cJSON_ReplaceItemInObjectCaseSensitive(station, "constant_sets", cJSON_CreateArray());
            cJSON_ReplaceItemInObjectCaseSensitive(station, "recommended_set_id", cJSON_CreateNull());
        }
        encoded = cJSON_PrintUnformatted(station); if (!encoded) exit(2);
        fprintf(out, "%s\n", encoded); free(encoded); cJSON_Delete(station);
    }
    fclose(out); free(text);
    otc_open_options_init(&open_options); open_options.commercial_only = true;
    CHECK_STATUS(otc_open_file(path, &open_options, &release), OTC_OK);
    if (!release) return;
    CHECK_STATUS(otc_require_station(release, "OTC-P-0035", &subordinate), OTC_OK);
    otc_predict_opts_init(&options); otc_prediction_info_init(&info); options.info = &info;
    first = otc_heights_at(release, subordinate, &options, &when, 1, &height);
    if (first == OTC_E_NOT_BUILT) {
        otc_prediction_info_clear(&info); otc_station_free(subordinate); otc_close(release); return;
    }
    CHECK_STATUS(first, OTC_OK);
    CHECK(info.set_id && !strcmp(info.set_id, "OTC-P-0001/noaa-z"));
    CHECK_STATUS(otc_extremes(release, subordinate, &options, when, when + 86400, events, 16, &count), OTC_OK);
    CHECK(info.set_id && !strcmp(info.set_id, "OTC-P-0001/noaa-z"));
    otc_prediction_info_clear(&info); otc_station_free(subordinate); otc_close(release);
}

static const cJSON *get(const cJSON *object, const char *key)
{
    return cJSON_GetObjectItemCaseSensitive(object, key);
}

static int string_is(const cJSON *object, const char *key, const char *expected)
{
    const cJSON *value = get(object, key);
    return cJSON_IsString(value) && !strcmp(value->valuestring, expected);
}

static int number_is(const cJSON *object, const char *key, double expected)
{
    const cJSON *value = get(object, key);
    return cJSON_IsNumber(value) && value->valuedouble == expected;
}

static cJSON *station_json(const otc_station_t *station)
{
    size_t needed = 0;
    char *text;
    cJSON *value;
    CHECK_STATUS(otc_station_raw_json(station, NULL, 0, &needed), OTC_OK);
    text = malloc(needed);
    if (!text) exit(2);
    CHECK_STATUS(otc_station_raw_json(station, text, needed, &needed), OTC_OK);
    value = cJSON_Parse(text); free(text); CHECK(value != NULL);
    return value;
}

static char *datum_json(otc_release *release, const otc_station_t *station, const char *set_id)
{
    size_t needed = 0, small_needed = 0;
    char small[2] = {'x', 'x'}, *text;
    CHECK_STATUS(otc_datum_sources_json(release, station, set_id, NULL, 0, &needed), OTC_OK);
    CHECK(needed > 1);
    text = malloc(needed);
    if (!text) exit(2);
    CHECK_STATUS(otc_datum_sources_json(release, station, set_id, text, needed, &needed), OTC_OK);
    CHECK_STATUS(otc_datum_sources_json(release, station, set_id, small, sizeof small, &small_needed), OTC_E_BUFFER_TOO_SMALL);
    CHECK(small_needed == needed && small[1] == '\0');
    return text;
}

static void test_discovery(otc_release *release, otc_station_t *station, otc_station_t *competitor)
{
    char *text = datum_json(release, station, NULL);
    cJSON *result = cJSON_Parse(text), *raw = station_json(station), *decoded;
    const cJSON *declarations, *alternatives, *source, *retained, *item, *binding;
    const cJSON *offsets = get(raw, "subordinate_offsets");
    const cJSON *wrapper = cJSON_GetArrayItem(get(raw, "subordinate_offset_alternatives"), 0);
    size_t i, needed = 99;
    char invalid[2] = {'x', 'x'};
    CHECK(result != NULL);
    CHECK(cJSON_GetArraySize(result) == 5);
    CHECK(string_is(result, "station_id", "OTC-P-0035"));
    CHECK(string_is(result, "selected_set_id", "OTC-P-0035/fes2022"));
    binding = get(result, "prediction_binding");
    CHECK(string_is(binding, "status", "unbound"));
    CHECK(cJSON_IsNull(get(binding, "chart_datum")));
    CHECK(cJSON_GetArraySize(get(binding, "limitations")) == 1);
    item = cJSON_GetArrayItem(get(binding, "limitations"), 0);
    CHECK(cJSON_IsString(item) && !strcmp(item->valuestring, "model_zero_not_bound_to_chart_datum"));
    declarations = get(result, "declarations"); alternatives = get(result, "alternative_paths");
    CHECK(cJSON_GetArraySize(declarations) == 9);
    CHECK(cJSON_GetArraySize(alternatives) == 3);
    source = cJSON_GetArrayItem(get(raw, "source_records"), 0);
    retained = get(source, "retained_datums");
    for (i = 0; i < 4; i++) {
        item = cJSON_GetArrayItem(declarations, (int)i);
        CHECK(string_is(item, "scope", "station"));
        CHECK(cJSON_IsNull(get(item, "set_id")));
        CHECK(string_is(item, "disposition", "metadata_only"));
        CHECK(cJSON_GetArraySize(get(item, "published_set_ids")) == 0);
        CHECK(cJSON_Compare(get(item, "candidate"), cJSON_GetArrayItem(retained, (int)i), 1));
        CHECK(cJSON_Compare(get(item, "provenance"), get(source, "provenance"), 1));
    }
    item = get(cJSON_GetArrayItem(declarations, 0), "candidate");
    CHECK(number_is(get(item, "values"), "msl", 1.12));
    CHECK(string_is(item, "frame", "synthetic_station_datum"));
    CHECK(string_is(get(item, "epoch"), "name", "NTDE 1983-2001"));
    CHECK(cJSON_GetArraySize(get(item, "restrictions")) == 1);
    CHECK(string_is(get(cJSON_GetArrayItem(declarations, 1), "candidate"), "units", "hours"));
    CHECK(number_is(get(get(cJSON_GetArrayItem(declarations, 1), "candidate"), "values"), "hwi", 2));
    CHECK(string_is(get(cJSON_GetArrayItem(declarations, 2), "candidate"), "units", "unknown"));
    CHECK(cJSON_Compare(get(cJSON_GetArrayItem(declarations, 1), "candidate"), get(cJSON_GetArrayItem(declarations, 3), "candidate"), 1));
    item = cJSON_GetArrayItem(declarations, 4);
    CHECK(string_is(item, "candidate", "Synthetic Station Datum"));
    CHECK(string_is(item, "scope", "station"));
    decoded = cJSON_Parse(get(get(source, "original_metadata"), "harmonic_models_json")->valuestring);
    CHECK(decoded != NULL);
    CHECK(cJSON_Compare(get(cJSON_GetArrayItem(declarations, 5), "candidate"), get(cJSON_GetArrayItem(decoded, 0), "datum"), 1));
    cJSON_Delete(decoded);
    CHECK(string_is(cJSON_GetArrayItem(declarations, 6), "scope", "set"));
    CHECK(string_is(cJSON_GetArrayItem(declarations, 6), "set_id", "OTC-P-0035/fes2022"));
    CHECK(cJSON_Compare(get(cJSON_GetArrayItem(declarations, 7), "candidate"), get(offsets, "datum"), 1));
    CHECK(cJSON_IsNull(get(cJSON_GetArrayItem(declarations, 7), "source")));
    CHECK(string_is(cJSON_GetArrayItem(declarations, 8), "scope", "offset"));
    CHECK(cJSON_Compare(get(cJSON_GetArrayItem(declarations, 8), "provenance"), get(get(wrapper, "offsets"), "provenance"), 1));
    CHECK(string_is(cJSON_GetArrayItem(alternatives, 0), "kind", "set"));
    CHECK(string_is(cJSON_GetArrayItem(alternatives, 1), "offset_id", "OTC-P-0035/subordinate-offsets/OTC-P-0001"));
    item = cJSON_GetArrayItem(alternatives, 2);
    CHECK(string_is(item, "offset_id", "OTC-P-0035/stored/alternative"));
    CHECK(cJSON_Compare(get(item, "datum"), get(get(wrapper, "offsets"), "datum"), 1));
    CHECK(cJSON_GetArraySize(get(item, "qualifications")) == 2);
    CHECK(string_is(cJSON_GetArrayItem(get(item, "qualifications"), 0), "value", "flagged"));
    CHECK(cJSON_Compare(get(cJSON_GetArrayItem(get(item, "qualifications"), 1), "value"), get(get(wrapper, "offsets"), "qc_flags"), 1));
    free(text); cJSON_Delete(result);

    text = datum_json(release, station, "OTC-P-0035/fes2022"); result = cJSON_Parse(text);
    CHECK(cJSON_GetArraySize(get(result, "declarations")) == 7);
    CHECK(cJSON_GetArraySize(get(result, "alternative_paths")) == 3);
    for (i = 0; i < (size_t)cJSON_GetArraySize(get(result, "declarations")); i++)
        CHECK(!string_is(cJSON_GetArrayItem(get(result, "declarations"), (int)i), "scope", "offset"));
    free(text); cJSON_Delete(result);
    text = datum_json(release, competitor, "OTC-P-0042/noaa-c-ok"); result = cJSON_Parse(text);
    CHECK(string_is(result, "selected_set_id", "OTC-P-0042/noaa-c-ok"));
    CHECK(cJSON_GetArraySize(get(result, "alternative_paths")) == 4);
    CHECK(string_is(get(result, "prediction_binding"), "status", "bound"));
    free(text); cJSON_Delete(result);
    CHECK_STATUS(otc_datum_sources_json(release, station, "missing-set", invalid, sizeof invalid, &needed), OTC_E_INVALID_ARGUMENT);
    CHECK(needed == 0 && invalid[0] == '\0');
    CHECK_STATUS(otc_datum_sources_json(release, station, NULL, NULL, 2, &needed), OTC_E_INVALID_ARGUMENT);
    CHECK(needed == 0);
    cJSON_Delete(raw);
}

static void test_predictions(otc_release *release, otc_station_t *station, otc_station_t *reference)
{
    const int64_t start = INT64_C(1798790400), stop = INT64_C(1798876800);
    const int64_t times[] = {INT64_C(1798790400), INT64_C(1798794000)};
    otc_predict_opts options;
    otc_prediction_info info;
    otc_extreme_t defaults[16], model[16], reference_events[16];
    otc_height_t continuous[2], explicit_model[2];
    size_t count = 0, model_count = 0, reference_count = 0, i;
    otc_status status;
    otc_predict_opts_init(&options); otc_prediction_info_init(&info); options.info = &info;
    status = otc_extremes(release, station, &options, start, stop, defaults, 16, &count);
    if (status == OTC_E_NOT_BUILT) {
        CHECK_STATUS(otc_heights_at(release, station, &options, times, 2, continuous), OTC_E_NOT_BUILT);
        otc_prediction_info_clear(&info); return;
    }
    CHECK_STATUS(status, OTC_OK);
    CHECK(count == 4);
    CHECK(info.method == OTC_PREDICTION_METHOD_FOLDED_OFFSETS);
    CHECK(info.reference_station_id && !strcmp(info.reference_station_id, "OTC-P-0001"));
    CHECK(info.offset_id && !strcmp(info.offset_id, "OTC-P-0035/subordinate-offsets/OTC-P-0001"));
    CHECK(!info.historical_offsets);
    options.set_id = "OTC-P-0035/fes2022";
    CHECK_STATUS(otc_extremes(release, station, &options, start, stop, model, 16, &model_count), OTC_OK);
    CHECK(info.method == OTC_PREDICTION_METHOD_HARMONIC && info.reference_station_id == NULL);
    CHECK(info.set_id && !strcmp(info.set_id, options.set_id));
    CHECK(model_count == 4);
    CHECK(defaults[0].t != model[0].t || defaults[0].height_m != model[0].height_m);
    options.set_id = "OTC-P-0001/noaa"; options.datum = "chart";
    CHECK_STATUS(otc_extremes(release, reference, &options, start - 2220, stop - 2220, reference_events, 16, &reference_count), OTC_OK);
    CHECK(reference_count == count);
    for (i = 0; i < count && i < reference_count; i++) {
        CHECK(defaults[i].t == reference_events[i].t + 2220);
        CHECK(defaults[i].type == reference_events[i].type);
        CHECK(fabs(defaults[i].height_m - 0.9 * reference_events[i].height_m) < 1e-12);
    }
    options.set_id = NULL; options.datum = NULL;
    CHECK_STATUS(otc_heights_at(release, station, &options, times, 2, continuous), OTC_OK);
    CHECK(info.method == OTC_PREDICTION_METHOD_HARMONIC);
    options.set_id = "OTC-P-0035/fes2022";
    CHECK_STATUS(otc_heights_at(release, station, &options, times, 2, explicit_model), OTC_OK);
    for (i = 0; i < 2; i++) CHECK(continuous[i].height_m == explicit_model[i].height_m);
    options.datum = "chart";
    CHECK_STATUS(otc_extremes(release, station, &options, start, stop, model, 16, &model_count), OTC_E_DATUM_UNAVAILABLE);
    CHECK(model_count == 0 && info.set_id == NULL);
    options.datum = NULL; options.offset_id = "OTC-P-0035/subordinate-offsets/OTC-P-0001";
    CHECK_STATUS(otc_extremes(release, station, &options, start, stop, model, 16, &model_count), OTC_E_INVALID_ARGUMENT);
    options.set_id = NULL;
    CHECK_STATUS(otc_extremes(release, station, &options, start, stop, model, 16, &model_count), OTC_OK);
    CHECK(model_count == count && info.method == OTC_PREDICTION_METHOD_FOLDED_OFFSETS);
    for (i = 0; i < count && i < model_count; i++) {
        CHECK(defaults[i].t == model[i].t);
        CHECK(defaults[i].type == model[i].type);
        CHECK(defaults[i].height_m == model[i].height_m);
    }
    CHECK_STATUS(otc_heights_at(release, station, &options, times, 2, continuous), OTC_OK);
    CHECK(info.method == OTC_PREDICTION_METHOD_FOLDED_OFFSETS && info.set_id == NULL);
    CHECK(info.reference_set_id && !strcmp(info.reference_set_id, "OTC-P-0001/noaa"));
    CHECK(info.reference_source_version && !strcmp(info.reference_source_version, "20991231"));
    CHECK(info.source_note && strstr(info.source_note, "explicitly selected preserved profile"));
    CHECK(info.offset_source == NULL && info.offset_source_version == NULL);
    options.offset_id = NULL; options.set_id = "missing-set";
    CHECK_STATUS(otc_extremes(release, station, &options, start, stop, model, 16, &model_count), OTC_E_INVALID_ARGUMENT);
    otc_prediction_info_clear(&info);
}

static void test_prediction_options_layout(otc_release *release, otc_station_t *station)
{
    /* The released options ABI before the profile extension. */
    typedef struct {
        size_t struct_size;
        int64_t step_s;
        const char *datum, *set_id;
        int64_t bin_number;
        otc_prediction_info *info;
        const char *offset_id;
    } legacy_options;
    const size_t old_size = sizeof(legacy_options);
    const int64_t start = INT64_C(1798790400), stop = INT64_C(1798876800);
    union {
        otc_predict_opts options;
        unsigned char bytes[sizeof(otc_predict_opts) + 8];
    } buffer;
    otc_extreme_t events[16];
    otc_prediction_info info;
    size_t count, i;
    otc_status status;

    memset(buffer.bytes, 0xa5, sizeof buffer.bytes);
    CHECK(offsetof(otc_predict_opts, profile) == old_size);
    otc_predict_opts_init(&buffer.options);
    CHECK(buffer.options.struct_size == old_size && buffer.options.step_s == 600);
    for (i = old_size; i < sizeof buffer.bytes; i++) CHECK(buffer.bytes[i] == 0xa5);
    otc_prediction_info_init(&info);
    buffer.options.info = &info;
    status = otc_extremes(release, station, &buffer.options, start, stop, events, 16, &count);
    if (status == OTC_E_NOT_BUILT) {
        otc_prediction_info_clear(&info);
        return;
    }
    CHECK_STATUS(status, OTC_OK);
    CHECK(info.method == OTC_PREDICTION_METHOD_FOLDED_OFFSETS);
    CHECK(otc_prediction_info_source(&info) && !strcmp(otc_prediction_info_source(&info), "noaa"));
    for (i = old_size; i < sizeof buffer.bytes; i++) CHECK(buffer.bytes[i] == 0xa5);

    CHECK_STATUS(otc_predict_opts_init_sized(&buffer.options, sizeof buffer.options), OTC_OK);
    CHECK(buffer.options.struct_size == sizeof buffer.options && buffer.options.profile == NULL);
    buffer.options.info = &info;
    buffer.options.profile = "official";
    CHECK_STATUS(otc_extremes(release, station, &buffer.options, start, stop, events, 16, &count), OTC_OK);
    CHECK(info.method == OTC_PREDICTION_METHOD_HARMONIC);
    CHECK(otc_prediction_info_requested_profile(&info) && !strcmp(otc_prediction_info_requested_profile(&info), "official"));
    CHECK(otc_prediction_info_resolved_profile(&info) && !strcmp(otc_prediction_info_resolved_profile(&info), "official"));
    CHECK(otc_prediction_info_selection_status(&info) && !strcmp(otc_prediction_info_selection_status(&info), "unmeasured"));
    CHECK(otc_prediction_info_selection_evidence(&info) == NULL);
    buffer.options.profile = "unknown-profile";
    CHECK_STATUS(otc_extremes(release, station, &buffer.options, start, stop, events, 16, &count), OTC_E_INVALID_ARGUMENT);
    CHECK(count == 0 && otc_prediction_info_requested_profile(&info) == NULL);
    for (i = sizeof buffer.options; i < sizeof buffer.bytes; i++) CHECK(buffer.bytes[i] == 0xa5);
    otc_prediction_info_clear(&info);
}

static void test_datum_fallback_buffer(otc_release *release, otc_station_t *reference)
{
    char out[sizeof "null"] = "bad";
    otc_status status = otc_datum_level_fallback_json(
        release, reference, "OTC-P-0001/noaa", "mllw", out, sizeof out, NULL);
    if (status == OTC_E_NOT_BUILT) return;
    CHECK_STATUS(status, OTC_OK);
    CHECK(!strcmp(out, "null"));
}

int main(void)
{
    char *dir = test_tmpdir(), *path, *meta_path, *owned;
    otc_release *release = NULL, *other = NULL;
    otc_station_t *station = NULL, *reference = NULL, *competitor = NULL;
    size_t needed = 99;
    cJSON *after_close;
    write_chunks(dir, "OTC_20991231.7.meta.json", meta_chunks, sizeof meta_chunks / sizeof meta_chunks[0]);
    write_chunks(dir, "OTC_20991231.7.jsonl", station_chunks, sizeof station_chunks / sizeof station_chunks[0]);
    path = test_join(dir, "OTC_20991231.7.jsonl");
    CHECK_STATUS(otc_open_file(path, NULL, &release), OTC_OK);
    if (!release) return test_done("test_noaa_events_datum");
    CHECK_STATUS(otc_require_station(release, "OTC-P-0035", &station), OTC_OK);
    CHECK_STATUS(otc_require_station(release, "OTC-P-0001", &reference), OTC_OK);
    CHECK_STATUS(otc_require_station(release, "OTC-P-0042", &competitor), OTC_OK);
    if (!station || !reference || !competitor) return test_done("test_noaa_events_datum");
    test_discovery(release, station, competitor);
    test_predictions(release, station, reference);
    test_prediction_options_layout(release, station);
    test_datum_fallback_buffer(release, reference);
    CHECK_STATUS(otc_open_file(path, NULL, &other), OTC_OK);
    CHECK_STATUS(otc_datum_sources_json(other, station, NULL, NULL, 0, &needed), OTC_E_INVALID_ARGUMENT);
    CHECK(needed == 0);
    otc_close(other);
    owned = datum_json(release, station, NULL);
    otc_station_free(station); otc_station_free(reference); otc_station_free(competitor); otc_close(release);
    after_close = cJSON_Parse(owned);
    CHECK(string_is(after_close, "station_id", "OTC-P-0035"));
    cJSON_Delete(after_close); free(owned);
    test_strict_prediction_fallback(path);
    write_chunks(dir, "OTC_20991231.7.meta.json", meta_chunks, sizeof meta_chunks / sizeof meta_chunks[0]);
    write_chunks(dir, "OTC_20991231.7.jsonl", station_chunks, sizeof station_chunks / sizeof station_chunks[0]);
    test_strict_reference_choice(dir, path);
    meta_path = test_join(dir, "OTC_20991231.7.meta.json");
    remove(path); remove(meta_path);
    free(path); free(meta_path);
#ifndef _WIN32
    rmdir(dir);
#endif
    free(dir);
    return test_done("test_noaa_events_datum");
}
