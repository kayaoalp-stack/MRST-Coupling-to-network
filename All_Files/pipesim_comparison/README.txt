Pipeline comparison with PIPESIM

This folder holds the comparison of the pipeline model of MRST_Coupled_Network.m with
PIPESIM for the trunkline of the paper (Section 2.3, Table 2, Figs. 3 and 4).

Set-up

-   Trunkline: 95 km; the first 60 km flat, then 35 km rising 1,000 m to the outlet.
-   Both models get the gas rate, the water–gas ratio (WGR) and the outlet pressure, and
    compute the inlet pressure.
-   Both use the revised Beggs and Brill correlation. The code uses Peng–Robinson methane
    and the Lee–Gonzalez–Eakin viscosity; PIPESIM uses a black-oil gas.
-   Code side: segments of 475 m, roughness 0.0009 in, isothermal 10 °C, as set in
    trunkline_inlet_pressure.m. (The coupled model uses the same line with 10 °C falling
    to 3 °C on the rise.)
-   Cases whose inlet pressure would be above 600 bar are not compared (23 cases of Set
    A).

PIPESIM model

Flow Model
Pipesim version 2024.3
One click run 

Files

-   setA_wide_range.csv
    -   Content: Set A, 540 cases: inner diameter 10–20 in, gas rate 2–15 × 10⁶ sm³/d, WGR
        0–50 STB/MMscf, outlet 50/100/150 bar; 517 compared
-   setB_operating_range.csv
    -   Content: Set B, 693 cases: inner diameter 16–20 in, gas rate 1–17.5 × 10⁶ sm³/d,
        WGR 0–15 STB/MMscf, outlet 50/80/120 bar
-   profile_cases_ABCD.csv
    -   Content: The four profile cases of Fig. 4 (outlet 50 bar): inlet pressure, liquid
        hold-up volume and largest erosional velocity ratio in both models
-   trunkline_inlet_pressure.m
    -   Content: Inlet pressure of the trunkline for one case, with the pipe-flow
        functions of MRST_Coupled_Network.m
-   run_comparison.m
    -   Content: Recomputes the code side of a set and compares it with the stored values
-   [PIPESIM model file]
    -   Content: Flow_model used for simulations mentioned in the paper.

Columns of the two sets: case number, inner diameter (in), gas rate (10⁶ sm³/d), WGR
(STB/MMscf), outlet pressure (bar), inlet pressure of PIPESIM and of the code (bar), flow
pattern in the code, and the difference in pressure drop, (code − PIPESIM)/PIPESIM in %.
Set B also gives the mean hold-up, the liquid hold-up volume, the largest mixture velocity
and erosional velocity ratio, and both pressure drops.

Summary of the results

-   Cases run / compared
    -   Set A: wide range: 540 / 517
    -   Set B: operating range: 693 / 693
-   Mean difference in pressure drop
    -   Set A: wide range: −0.8%
    -   Set B: operating range: +0.5%
-   Mean absolute difference
    -   Set A: wide range: 1.8%
    -   Set B: operating range: 1.5%
-   Cases within ±5%
    -   Set A: wide range: 514 (99.4%)
    -   Set B: operating range: 686 (99.0%)

Recompute the code side

In MATLAB or GNU Octave, in this folder:

    R = run_comparison('setB_operating_range.csv');      % all 693 cases, about 1-3 s each
    R = run_comparison('setA_wide_range.csv', 20);       % the first 20 cases of Set A
    [Pin, Vhold] = trunkline_inlet_pressure(50, 10, 5, 18);   % profile case A

The recomputed inlet pressures agree with the stored values to 0.001 bar.
