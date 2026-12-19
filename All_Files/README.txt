MRST coupled reservoir–network model for offshore gas fields

This repository holds the code and input files of the paper "An open-source coupled
reservoir–network model for offshore gas fields using MRST, verified against commercial
software"

The MATLAB script couples a dry-gas and water reservoir model in MRST with a steady-state
model of the production network: lift (VFP) tables for the tubing, flowlines from each
well to a subsea manifold, and a 95 km trunkline that rises 1,000 m to an onshore sink at
a fixed pressure. The pipelines use the revised Beggs and Brill correlation with the Payne
et al. hold-up factor and Peng–Robinson methane. At every report step, the model gives the
rates and pressures of the wells, the manifold pressure, and the pressure, liquid hold-up
and velocity along the trunkline.

Files

-   MRST_Coupled_Network.m
    -   Content: The coupled model: one script, with all settings at the top
-   fieldB_vfp.txt
    -   Content: Lift table of the wells (ECLIPSE VFPPROD, FIELD units)
-   SINGLE_WELL/SINGLE_WELL.DATA
    -   Content: ECLIPSE deck with the fluid and rock tables
-   docs/USER_GUIDE.txt
    -   Content: Inputs, settings, outputs, expected behaviour and how-to examples
-   reference_results/coupled_cases_reference.csv
    -   Content: Results of the five cases of the paper, to check an installation
-   pipesim_comparison/
    -   Content: Inputs, results and scripts of the pipeline comparison with PIPESIM
        (Section 2.3 of the paper)
-   LICENSE
    -   Content: Licence

Requirements

-   MATLAB (tested with R2023b). No extra MATLAB toolbox is needed.
-   MRST, release 2023b (https://doi.org/10.5281/zenodo.10039742), with the modules
    co2lab, ad-core, ad-props, ad-blackoil, mrst-gui, incomp and deckformat. In newer MRST
    releases, co2lab is split into co2lab-common and co2lab-ve; use these two names in the
    mrstModule add line.
-   Excel charts inside the result workbooks need Windows and Excel. Without them, the
    data sheets are still written.
-   A standard PC. On a laptop with an Intel Core i7-8565U processor and 32 GB of memory,
    one case takes 24–67 min and the five cases about 3 h.

Installation and first run

1.  Install MATLAB and MRST, and run MRST's startup.m.
2.  Download this repository and keep the file layout (the script, fieldB_vfp.txt and the
    SINGLE_WELL folder in one folder).
3.  In MATLAB, go to the repository folder and run MRST_Coupled_Network.

The script runs the five cases of the paper one after the other, without prompts. To run
one case only, set run_cases in the SETTINGS block, for example run_cases = 1; for the
base case.

The five cases

-   Base
    -   Name in the paper: Base
    -   Trunkline (in): 16
    -   Sink (bar): 150
    -   Field target (10⁶ sm³/d): 4.6
    -   Wells: 4
    -   Porosity: 0.05
-   D12
    -   Name in the paper: Case 1
    -   Trunkline (in): 12
    -   Sink (bar): 150
    -   Field target (10⁶ sm³/d): 4.6
    -   Wells: 4
    -   Porosity: 0.05
-   D18
    -   Name in the paper: Case 2
    -   Trunkline (in): 18
    -   Sink (bar): 150
    -   Field target (10⁶ sm³/d): 4.6
    -   Wells: 4
    -   Porosity: 0.05
-   Sink100
    -   Name in the paper: Case 3
    -   Trunkline (in): 16
    -   Sink (bar): 100
    -   Field target (10⁶ sm³/d): 4.6
    -   Wells: 4
    -   Porosity: 0.05
-   Rate10
    -   Name in the paper: Case 4
    -   Trunkline (in): 16
    -   Sink (bar): 150
    -   Field target (10⁶ sm³/d): 10
    -   Wells: 9
    -   Porosity: 0.10

All cases run for 20 years from 1 January 2026 with calendar-monthly steps.

Results to expect

-   Base
    -   Plateau (years): 3.50
    -   Cumulative gas, 1 Jan 2046 (10⁹ sm³): 23.56
    -   Recovery (%): 26.16
    -   Cumulative water (10³ sm³): 329.2
-   Case 1 (D12)
    -   Plateau (years): 0.58
    -   Cumulative gas, 1 Jan 2046 (10⁹ sm³): 22.03
    -   Recovery (%): 24.46
    -   Cumulative water (10³ sm³): 301.3
-   Case 2 (D18)
    -   Plateau (years): 4.00
    -   Cumulative gas, 1 Jan 2046 (10⁹ sm³): 23.72
    -   Recovery (%): 26.34
    -   Cumulative water (10³ sm³): 332.1
-   Case 3 (Sink100)
    -   Plateau (years): 11.41
    -   Cumulative gas, 1 Jan 2046 (10⁹ sm³): 31.17
    -   Recovery (%): 34.62
    -   Cumulative water (10³ sm³): 500.3
-   Case 4 (Rate10)
    -   Plateau (years): 0.91
    -   Cumulative gas, 1 Jan 2046 (10⁹ sm³): 46.42
    -   Recovery (%): 25.77
    -   Cumulative water (10³ sm³): 592.5

These values come from MATLAB R2023b and MRST 2023b. Other versions can give small
differences. More results of each case are in
reference_results/coupled_cases_reference.csv.

Outputs

For each case, the script writes a result workbook mrst_coupled_results_<case>.xlsx, two
trunkline profile workbooks (..._trunk_holdup.xlsx, ..._trunk_velocity.xlsx) and a summary
figure. After the last case, it writes mrst_coupled_results_all_cases.xlsx with one row
per case and the field rates and manifold pressures of all cases side by side. The sheets
and columns are described in docs/USER_GUIDE.txt.

Pipeline comparison with PIPESIM

pipesim_comparison/ holds the cases and results of the comparison of the pipeline model
with PIPESIM (Set A: 540 cases over a wide range; Set B: 693 cases over the operating
range; four profile cases), the PIPESIM model of the trunkline, and two MATLAB/Octave
scripts that recompute the code side. See pipesim_comparison/README.txt.

How to cite


Licence

GNU General Public License v3.0, the same licence as MRST. See LICENSE.

Contact

Onur Alp Kaya, kayaoalp@gmail.com
