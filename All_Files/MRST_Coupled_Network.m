% =========================================================================
% MRST_Coupled_Network.m
% Coupled reservoir-network model of an offshore gas field (MRST + network)
% -------------------------------------------------------------------------
% Couples a dry-gas and water reservoir model in MRST with a steady-state
% model of the production network: lift (VFP) tables for the tubing, 12 in
% flowlines from each well to a subsea manifold, and a trunkline from the
% manifold to a sink at a fixed pressure. The pipelines use the revised
% Beggs and Brill correlation with the Payne et al. hold-up factor,
% Peng-Robinson methane and the Lee-Gonzalez-Eakin gas viscosity.
%
% Coupling, once per report step:
%   Plateau - every well is on gas-rate control at its share of the field
%     target. The well with the lowest arrival pressure at the manifold
%     sets the manifold pressure; the other wells are choked at the
%     wellhead. The step is accepted if the trunkline delivers the gas at
%     the sink pressure or above; if not, rate is moved from the weakest to
%     the strongest wells, and after six shifts the field enters decline.
%   Decline - the network gives each well a tubing-head pressure (THP). A
%     damped fixed-point iteration on the THPs couples the wells (local
%     productivity index and lift table) with the network. If it does not
%     settle, a direct search on the manifold pressure (bisection) finds
%     the operating point.
%   Wells that cannot flow against the network, or whose gas rate falls
%   below q_min_well, are shut in; when all wells are shut in, the field is
%   abandoned.
%
% Inputs (in the folder of this file):
%   SINGLE_WELL/SINGLE_WELL.DATA  ECLIPSE deck with the fluid and rock tables
%   fieldB_vfp.txt                lift table (ECLIPSE VFPPROD, FIELD units)
% Settings: SETTINGS block below (cases, time, options). No prompts.
% Outputs: one Excel workbook per case, trunkline profile workbooks, an
%   all-cases workbook and figures (see README.txt).
% Requirements: MATLAB and MRST with the modules co2lab, ad-core, ad-props,
%   ad-blackoil, mrst-gui, incomp and deckformat.
% Units in the settings: pressure bar, gas rate 10^6 sm3/d (MMscm/d),
%   diameter in, length m.
% Author: Onur Alp Kaya. Licence: see LICENSE.
% =========================================================================

clc
clear all
close all

%% Load modules
mrstModule add co2lab ad-core ad-props ad-blackoil mrst-gui incomp deckformat;

%% =====================================================================
%% SETTINGS (edit here; no prompts)
%% =====================================================================
global P1_C_CAP P1_BB_VARIANT
% --- reservoir and time (porosity is set per case below) ---
perm_input      = 250;         % permeability (mD)
Sg0_input       = 0.65;        % initial gas saturation
simYears_input  = 20;          % simulation length (years)
startYear_input = 2026;        % start: 1 January of this year
stepMode        = 'monthly';   % 'monthly' = calendar months (as INTERSECT reports); 'uniform' = nSteps equal steps
nSteps_input    = 240;         % used only when stepMode = 'uniform'
% --- cases: one click runs them all, one after the other ---
% names in the paper: Base, Case 1 = D12, Case 2 = D18, Case 3 = Sink100, Case 4 = Rate10
% wells: 4 = Wells B-E; 9 = Wells B-E plus W_E1-W_E5 (cells in the well table below)
%        name               trunkline  sink    field rate  wells  porosity
%                           ID (in)    (bar)   (MMscm/d)
CASES = {'Base',            16,        150,    4.6,        4,     0.05;
         'D12',             12,        150,    4.6,        4,     0.05;
         'D18',             18,        150,    4.6,        4,     0.05;
         'Sink100',         16,        100,    4.6,        4,     0.05;
         'Rate10',          16,        150,    10,         9,     0.10};
run_cases       = 1:size(CASES,1);   % cases to run, e.g. 5 = Rate10 only, [1 5] = Base and Rate10
q_min_well      = 0.1;         % MMscm/d. A decline well below this rate (the lowest rate of the
                               %   lift table), or one that cannot flow against the network, is shut
                               %   in for good; when every well is shut in the field is abandoned
split_choice    = 1;           % initial split: 1 = equal; 2 = 1.4/1.0/1.0/1.4 seed (4 wells only)
% --- model options (defaults = the model of the paper) ---
waterPVT        = 'deck';      % 'deck' = PVTW table of the deck (as INTERSECT); other = Bw 1, c_w 1e-7 /bar
rateType        = 'grat';      % 'grat' = gas-rate control (as INTERSECT); 'rate' = gas + water rate control
vfp_file        = 'fieldB_vfp.txt';
P1_C_CAP        = Inf;         % upper limit of the Beggs & Brill inclination coefficient C: Inf = none (as in the paper)
P1_BB_VARIANT   = 2;           % hold-up in transition/intermittent flow: 2 = revised (as in the paper); 0 = original; 1 = transition only
% --- output ---
live_plots      = false;       % live figure every step (true = slower; keep false for timed runs)
final_plots     = true;        % summary figure at the end of each run
write_excel     = true;        % result workbooks
tp_every_years  = 2;           % trunkline profile workbooks: one profile every ... years (+ the last step)
tp_dx_m         = 1000;        % spacing of the profile points along the trunkline (m)
iam_compare_file = '';         % optional INTERSECT-PIPESIM export for overlays, e.g. 'Plotting_0030.xlsx'

% Basic sanitisation
perm_input = max(perm_input, 1e-3);
Sg0_input  = min(max(Sg0_input, 0.0), 1.0);
simYears_input = max(simYears_input, eps);
nSteps_input   = max(round(nSteps_input), 1);
startYear_input = min(max(round(startYear_input), 1900), 2200);
if split_choice ~= 2, split_choice = 1; end
if ~isempty(iam_compare_file) && exist(iam_compare_file, 'file') ~= 2
    fprintf('IAM comparison file %s not found - running without overlays.\n', iam_compare_file);
    iam_compare_file = '';
end

% Simulation calendar start (1 January of startYear_input).
sim_start_dt = datetime(startYear_input, 1, 1);
run_cases = run_cases(:)';
fprintf(['\n%d case(s), %.1f years each from %d-01-01 (%s steps); perm %.0f mD, Sg0 %.2f, ' ...
         'water %s, wells on %s, C limit %g, hold-up variant %d\n'], numel(run_cases), simYears_input, ...
    startYear_input, stepMode, perm_input, Sg0_input, waterPVT, rateType, P1_C_CAP, P1_BB_VARIANT);
for ic = run_cases
    fprintf('  %d. %-14s D %2g in, sink %3g bar, %5.2f MMscm/d, %d wells, porosity %.2f\n', ...
        ic, CASES{ic,1}, CASES{ic,2}, CASES{ic,3}, CASES{ic,4}, CASES{ic,5}, CASES{ic,6});
end
fprintf('\n');

%% Lift (VFP) table: BHP <-> THP of each well
% Gas axis of the table: MSCF/d = sm3/d / 28.3168
if exist(vfp_file, 'file') ~= 2
    error(['VFP file not found: ' vfp_file '. Place it in the working directory.']);
end
VFP = load_vfp(vfp_file);
VFP.gas_div = 28.3168;   % sm3/d per MSCF/d (plain unit conversion)
fprintf('VFP gas axis: Q[sm3/d] / %.4f = MSCF/d\n', VFP.gas_div);
fprintf('Loaded VFP table "%s": %d gas x %d THP x %d WGR nodes.\n', ...
    vfp_file, numel(VFP.gas), numel(VFP.thp), numel(VFP.wgr));
fprintf('  GAS  %.0f..%.0f MSCF/d | THP %.0f..%.0f psia | WGR %.4g..%.4g STB/MSCF\n\n', ...
    VFP.gas(1), VFP.gas(end), VFP.thp(1), VFP.thp(end), VFP.wgr(1), VFP.wgr(end));
fprintf(['  Valid envelope (per well): rate %.2f..%.2f MMscm/d | THP %.0f..%.0f bar | ' ...
         'BHP body %.0f..%.0f bar. Lookups outside are clamped (one-time warning).\n\n'], ...
    VFP.gas(1)*VFP.gas_div/1e6, VFP.gas(end)*VFP.gas_div/1e6, VFP.thp(1)/14.5038, VFP.thp(end)/14.5038, ...
    min(VFP.BHP(VFP.BHP>0))/14.5038, max(VFP.BHP(:))/14.5038);

%% Grid; the rock is set per case in the case loop
[nx,ny,nz] = deal(40,40,10);
G = computeGeometry( cartGrid([nx,ny,nz], [20000 20000 20]) );

gravity on;
g = gravity;

%% Fluid properties (deck tables fitted with degree-4 polynomials)
p_ref = 344.75*barsa;
t_ref = 50 + 273.15;

fluid = initSimpleADIFluid('phases', 'WG', ...
                           'mu',      [1*centi*poise, 0.01*centi*poise], ...
                           'rho',     [1021.4, 0.6801]*kilogram/meter^3 , ...
                           'n',       [5, 3], ...
                           'pRef',    p_ref, ...
                           'tref',    t_ref, ...
                           'b',       [1,1/0.0033], ...
                           'smin',    [0.25 0.10], ...
                           'cR',      4.35e-7/barsa, ...
                           'c',       [1e-7, 1e-4]/barsa);

fn = fullfile("SINGLE_WELL/SINGLE_WELL.DATA");
deck = readEclipseDeck(fn);
deck = convertDeckUnits(deck);
fluid2 = initDeckADIFluid(deck);

p = linspace(1*barsa, 400*barsa, 400);

% muW with degree 4 polyfit
xmuw = polyfit(p, fluid2.muW(p), 4);
fluid.muW = @(p,varargin) ((p.^4)*xmuw(1)) + ((p.^3)*xmuw(2)) + ((p.^2)*xmuw(3)) + ((p.^1)*xmuw(4)) + xmuw(5);

% pvMultR with degree 4 polyfit
xpvm = polyfit(p, fluid2.pvMultR(p), 4);
fluid.pvMultR = @(p,varargin) ((p.^4)*xpvm(1)) + ((p.^3)*xpvm(2)) + ((p.^2)*xpvm(3)) + ((p.^1)*xpvm(4)) + xpvm(5);

% bG with degree 4 polyfit
x = polyfit(p, fluid2.bG(p), 4);
fluid.bG = @(p,varargin) ((p.^4)*x(1)) + ((p.^3)*x(2)) + ((p.^2)*x(3)) + ((p.^1)*x(4)) + x(5);

% muG with degree 4 polyfit
xx = polyfit(p, fluid2.muG(p), 4);
fluid.muG = @(p,varargin) ((p.^4)*xx(1)) + ((p.^3)*xx(2)) + ((p.^2)*xx(3)) + ((p.^1)*xx(4)) + xx(5);

% Relative permeabilities
fluid.krG = fluid2.krG;
fluid.krW = fluid2.krW;

% Water from the PVTW table of the deck (Bw 0.993 at 304.75 bar,
% c_w 3.73e-5 /bar), as INTERSECT; otherwise Bw = 1, c_w = 1e-7 /bar.
if strcmpi(waterPVT, 'deck')
    bW_deck  = fluid2.bW;
    fluid.bW = @(p, varargin) bW_deck(p);
end

%% Initial state (uniform pressure; gas saturation from SETTINGS)
initStatee.pressure = repmat(344.75*barsa, G.cells.num, 1);
initStatee.s = repmat([1-Sg0_input, Sg0_input], G.cells.num, 1);  % [Sw Sg]


%% SIMULATION SETUP
% Calendar months (as the INTERSECT reports) or equal steps.
t0_dn = datenum(startYear_input, 1, 1);
if strcmpi(stepMode, 'monthly')
    tRep_dn  = datenum(startYear_input, 1 + (1:round(12*simYears_input)), 1);   % 1st of each month
    dT_array = diff([t0_dn, tRep_dn])' * day;                                      % [s]
    Sim_Time = sum(dT_array);
else
    Sim_Time = simYears_input*year;
    dT_array = repmat(Sim_Time/nSteps_input, nSteps_input, 1);
end
n_timesteps = numel(dT_array);

% Total simulated duration in years, used for dynamic plot x-axes
sim_duration_years = Sim_Time / year;

%% =====================================================================
%% CASE LOOP - one full coupled run per case of CASES
%% =====================================================================
% Per case: rock, model, IGIP, wells and network; then history, live figure,
% main loop, summary, final figure and Excel export. A case that fails is
% reported and the next case starts.
n_sens  = numel(run_cases);
SENS    = struct('name', cell(1, n_sens));
t_batch = tic;
for iD = 1:n_sens
ic = run_cases(iD);
case_name    = CASES{ic,1};
D_trunk      = CASES{ic,2};
sink_P_floor = CASES{ic,3};
Qfield_input = max(CASES{ic,4}, 0);
wellSet      = CASES{ic,5};
poro_input   = min(max(CASES{ic,6}, 1e-4), 0.6);
case_tag     = sprintf('%s_D%g_sink%g_Q%g_nW%d_phi%g', case_name, D_trunk, sink_P_floor, Qfield_input, wellSet, poro_input);
SENS(iD).name = case_name;  SENS(iD).tag = case_tag;  SENS(iD).ok = false;
fprintf('\n################################################################\n');
fprintf(' CASE %d / %d: %s\n', iD, n_sens, case_tag);
fprintf('################################################################\n');
try

%% Rock for this case (porosity per case)
poro = repmat(poro_input, G.cells.num, 1);
perm = repmat(perm_input, G.cells.num, 1);
G.rock = makeRock(G, perm(:)*milli*darcy, poro(:));
pv = sum(poreVolume(G, G.rock));

%% Wells (wellSet = 9 adds the five wells of the field-rate case)
% I, J = grid cell (500 m cells, centre at (I - 0.5)*500 m); x, y = position
% used for the flowline length to the manifold (Table 1 of the paper).
wellNames = {'Well_B', 'Well_C', 'Well_D', 'Well_E'};
wellIJ    = [10 10; 10 30; 30 10; 30 30];
wellXY    = [5000 5000; 5000 15000; 15000 5000; 15000 15000];
if wellSet == 9
    wellNames = [wellNames, {'W_E1', 'W_E2', 'W_E3', 'W_E4', 'W_E5'}];
    wellIJ    = [wellIJ; 20 20; 20 35; 20 5; 35 20; 5 20];
    wellXY    = [wellXY; 10000 10000; 10000 17500; 10000 2500; 17500 10000; 2500 10000];
elseif wellSet ~= 4
    error('wellSet must be 4 or 9.');
end
n_wells     = numel(wellNames);
perf_layers = 1:nz;                      % all 10 layers open

% Field plateau rate split among the wells (sum = Q_field), per-well cap.
Q_field_target = Qfield_input * 1e6;     % scm/day (field plateau)
well_cap       = 1.4e6;                  % scm/day, per-well cap (top of the lift table)
well_skin      = zeros(1, n_wells);      % skins 0
if split_choice == 2 && n_wells == 4
    seed = [1.4, 1.0, 1.0, 1.4];         % legacy seed, scaled to the field target
    target_rates = (seed / sum(seed)) * Q_field_target;
else
    target_rates = (ones(1, n_wells) / n_wells) * Q_field_target;   % equal split
end
target_rates = min(target_rates, well_cap);

%% Network parameters
manifold_coord = [7000, 5000];  % 2 km right of Well_B
pipe_lengths = sqrt(sum((wellXY - repmat(manifold_coord, n_wells, 1)).^2, 2)) / 1000;   % km (column)
fprintf('Flowline lengths to the manifold (km):\n');
for iw = 1:n_wells
    fprintf('  %-7s cell (%2d, %2d): %.2f km\n', wellNames{iw}, wellIJ(iw,1), wellIJ(iw,2), pipe_lengths(iw));
end
fprintf('\n');

%% Model setup
model = TwoPhaseWaterGasModel(G, G.rock, fluid, 0, 0);
model = model.validateModel();

%% Initial gas in place
% sG0 taken from the SAME user input that sets initStatee.s, so IGIP and the
% simulated starting gas volume can never disagree.
p0 = 344.75*barsa;
pvv = pv * fluid.pvMultR(p0);
sG0 = Sg0_input;
rhoG = fluid.bG(p0);
igip = pvv * sG0 * rhoG;
fprintf('Initial Gas In Place (IGIP): %.4e scm\n\n', igip);

% Optional INTERSECT-PIPESIM (IAM) case for overlays (this diameter, this sink pressure)
if ~isempty(iam_compare_file)
    IAMcmp = load_iam_block(iam_compare_file, D_trunk, sink_P_floor, sim_start_dt);
    if IAMcmp.ok
        fprintf('  IAM overlay loaded for D=%g in, sink=%.0f bar -> case "%s" (%d rows).\n', ...
                D_trunk, sink_P_floor, IAMcmp.matched_case, numel(IAMcmp.t_days));
    else
        fprintf('  [note] no IAM match for D=%g in, sink=%.0f bar - overlay skipped this run.\n', ...
                D_trunk, sink_P_floor);
    end
else
    IAMcmp = struct('ok', false);
end
fprintf('\n================================================================\n');
fprintf(' RUN %d / %d : %s\n', iD, n_sens, case_tag);
fprintf('================================================================\n');

% Initialize history
history.time_days = [];
history.time_years = [];
history.BHP = [];
history.THP = [];
history.Q_gas = [];
history.Q_water = [];
history.manifold_P = [];
history.sink_P = [];
history.rate_scaling = [];   % stores derived rate fraction (totalQ / design target)
history.RGIP = [];
history.avg_res_pressure = [];
history.iterations = [];
history.WGR_field = [];   % m3 water per million m3 gas (field total)
history.sink_P_floor = []; % user-entered sink pressure floor each step
history.plateau = [];      % 1 = plateau step, 0 = decline step

% Counters and trunkline profiles (this run)
n_choked      = 0;            % decline steps choked back to the rate limits
n_net_fb      = 0;            % decline steps solved by the manifold-pressure fallback
n_fb_reason   = zeros(1,4);   %   ... by reason (dead / infeasible / choked above capacity / unsettled)
TPc           = {};           % trunkline profiles (every tp_every_years and the last step)
tp_every_days = tp_every_years*365.2425;
plot_time_s   = 0;            % time spent on the live figure
n_decl_offbal = 0;            % check: decline steps with a well arrival > max(5 bar, 3%) off the manifold
arrival_dev_max = 0;          % check: largest |arrival - manifold| in decline (bar)

% The sink pressure is set per case and held CONSTANT for every timestep.

% Coupling parameters
sink_pressure = 250;  % Start comfortably above the floor (unconstrained)
max_iter_per_step = 5;
bhp_tolerance = 0.1;  % bar

fprintf('════════════════════════════════════════════════════════════\n');
fprintf('STARTING ITERATIVE COUPLED SIMULATION\n');
fprintf('  Total time: %.2f years, %d timesteps\n', simYears_input, n_timesteps);
fprintf('  Sink pressure floor = %.1f bar (entered once at startup)\n', sink_P_floor);
fprintf('════════════════════════════════════════════════════════════\n\n');

have_iam = isstruct(IAMcmp) && isfield(IAMcmp,'ok') && IAMcmp.ok;
if have_iam
    iam_dates = sim_start_dt + days(IAMcmp.t_days);
    n_iam = min(n_wells, size(IAMcmp.Gas, 2));   % the IAM file may hold fewer wells
end
colors = lines(n_wells);
names = wellNames;

%% SET UP LIVE PLOT FIGURE (optional)
if live_plots
live_fig = figure('Name', sprintf('LIVE: %s', case_tag), 'NumberTitle', 'off', ...
    'Position', [50 50 1700 1100]);
set(live_fig, 'Color', 'white');
% Axis handles stored so we can force auto-rescaling (dynamic x AND y) each
% frame (no fixed xlim/ylim).
axh = gobjects(12,1);

% =====================================================================
% LIVE LAYOUT (3x4). Panels 1-4 overlay the code (solid) against the
% matching INTERSECT-PIPESIM (IAM) case, if given (dashed, same colour per well): per-well
% GAS, WATER, BHP, THP. Panels 5-12 keep the code's own diagnostics.
% =====================================================================
% Panel 1: per-well GAS rate (code vs IAM)
axh(1) = subplot(3,4,1); hold on; grid on;
h_perwellQ = gobjects(n_wells,1);  h_iamQ = gobjects(n_wells,1);
for iw = 1:n_wells
    h_perwellQ(iw) = plot(NaT, nan, '-', 'LineWidth', 2, 'Color', colors(iw,:), 'DisplayName', names{iw});
end
if have_iam
    for iw = 1:n_iam
        h_iamQ(iw) = plot(iam_dates, IAMcmp.Gas(:,iw)/1e6, '--', 'LineWidth', 1.3, ...
            'Color', colors(iw,:), 'HandleVisibility','off');
    end
end
xlabel('Date'); ylabel('Rate (MMscm/d)');
title('Per-Well Gas: code (—) vs IAM (– –)'); legend('Location','best');

% Panel 2: per-well WATER rate (code vs IAM)
axh(2) = subplot(3,4,2); hold on; grid on;
h_perwellW = gobjects(n_wells,1);  h_iamW = gobjects(n_wells,1);
for iw = 1:n_wells
    h_perwellW(iw) = plot(NaT, nan, '-', 'LineWidth', 2, 'Color', colors(iw,:), 'DisplayName', names{iw});
end
if have_iam
    for iw = 1:n_iam
        h_iamW(iw) = plot(iam_dates, IAMcmp.Water(:,iw), '--', 'LineWidth', 1.3, ...
            'Color', colors(iw,:), 'HandleVisibility','off');
    end
end
xlabel('Date'); ylabel('Water rate (m^3/d)');
title('Per-Well Water: code (—) vs IAM (– –)'); legend('Location','best');

% Panel 3: per-well BHP (code vs IAM)
axh(3) = subplot(3,4,3); hold on; grid on;
h_bhp = gobjects(n_wells,1);  h_iamB = gobjects(n_wells,1);
for iw = 1:n_wells
    h_bhp(iw) = plot(NaT, nan, '-', 'LineWidth', 2, 'Color', colors(iw,:), 'DisplayName', names{iw});
end
if have_iam
    for iw = 1:n_iam
        h_iamB(iw) = plot(iam_dates, IAMcmp.BHP(:,iw), '--', 'LineWidth', 1.3, ...
            'Color', colors(iw,:), 'HandleVisibility','off');
    end
end
xlabel('Date'); ylabel('BHP (bar)');
title('Per-Well BHP: code (—) vs IAM (– –)'); legend('Location','best');

% Panel 4: per-well THP (code vs IAM)
axh(4) = subplot(3,4,4); hold on; grid on;
h_thp = gobjects(n_wells,1);  h_iamT = gobjects(n_wells,1);
for iw = 1:n_wells
    h_thp(iw) = plot(NaT, nan, '-', 'LineWidth', 2, 'Color', colors(iw,:), 'DisplayName', names{iw});
end
if have_iam
    for iw = 1:n_iam
        h_iamT(iw) = plot(iam_dates, IAMcmp.THP(:,iw), '--', 'LineWidth', 1.3, ...
            'Color', colors(iw,:), 'HandleVisibility','off');
    end
end
xlabel('Date'); ylabel('THP (bar)');
title('Per-Well THP: code (—) vs IAM (– –)'); legend('Location','best');

% Panel 5: Total Gas Production (code, + IAM field overlay if available)
axh(5) = subplot(3,4,5); hold on; grid on;
h_totalQ = plot(NaT, nan, 'b-', 'LineWidth', 2, 'DisplayName', 'code');
if have_iam
    plot(iam_dates, sum(IAMcmp.Gas,2)/1e6, 'k--', 'LineWidth', 1.3, 'DisplayName', 'IAM');
    legend('Location','best');
end
xlabel('Date'); ylabel('Rate (MMscm/d)');
title('Total Gas Production');

% Panel 6: Manifold Pressure (code)
axh(6) = subplot(3,4,6); hold on; grid on;
h_manifold = plot(NaT, nan, 'm-', 'LineWidth', 2);
xlabel('Date'); ylabel('Pressure (bar)');
title('Manifold Pressure');

% Panel 7: Remaining Gas In Place (code)
axh(7) = subplot(3,4,7); hold on; grid on;
h_rgip = plot(NaT, nan, 'b-', 'LineWidth', 2);
yline(igip/1e9, 'r--', 'IGIP');
xlabel('Date'); ylabel('Gas In Place (Gscm)');
title('Remaining Gas In Place');

% Panel 8: Recovery Factor (code)
axh(8) = subplot(3,4,8); hold on; grid on;
h_recovery = plot(NaT, nan, 'k-', 'LineWidth', 2);
xlabel('Date'); ylabel('Recovery (%)');
title('Recovery Factor');

% Panel 9: Network Pressure Evolution (code)
axh(9) = subplot(3,4,9); hold on; grid on;
h_netP_bhp = plot(NaT, nan, 'b-', 'LineWidth', 2, 'DisplayName', 'BHP avg');
h_netP_thp = plot(NaT, nan, 'r-', 'LineWidth', 2, 'DisplayName', 'THP avg');
h_netP_mfd = plot(NaT, nan, 'm-', 'LineWidth', 2, 'DisplayName', 'Manifold');
h_netP_sink = plot(NaT, nan, 'c-', 'LineWidth', 2, 'DisplayName', 'Sink');
xlabel('Date'); ylabel('Pressure (bar)');
title('Network Pressure Evolution'); legend('Location','best');

% Panel 10: Field Water-Gas Ratio (code)
axh(10) = subplot(3,4,10); hold on; grid on;
h_wgr = plot(NaT, nan, '-', 'LineWidth', 2, 'Color', [0 0.45 0.74]);
xlabel('Date'); ylabel('WGR (m^3 water / 10^6 m^3 gas)');
title('Field Water-Gas Ratio');

% Panel 11: Sink Pressure & user floor (code)
axh(11) = subplot(3,4,11); hold on; grid on;
h_sink = plot(NaT, nan, 'c-', 'LineWidth', 2);
h_sinkfloor = plot(NaT, nan, 'r--', 'LineWidth', 1.2);
xlabel('Date'); ylabel('Pressure (bar)');
title('Sink Pressure (cyan) & user floor (red)');

% Panel 12: Convergence Iterations (code)
axh(12) = subplot(3,4,12); hold on; grid on;
h_iter = plot(NaT, nan, 'bo-', 'LineWidth', 1);
xlabel('Date'); ylabel('Iterations');
title('Convergence Iterations');

sgtitle_handle = sgtitle('Simulation Progress: Step 0 / 0', 'FontWeight', 'bold');

drawnow;
end   % live_plots

%% MAIN LOOP - one timestep at a time
t_run = tic;                                  % run time (Summary sheet)
current_state = initStatee;

% Plateau allocation state (rate-controlled plateau, like conventional
% simulators). alloc is the per-well rate split (sum = Q_field, each <= cap),
% carried across timesteps and only adjusted when the network forces it.
alloc = target_rates(:);                      % scm/d, column
alloc = min(alloc, well_cap);
in_decline = false;                           % once true, stays true

% Decline warm start (THP-coupled fixed point): previous step's THP/Q
prev_THP_decl = [];  prev_Q_decl = [];  prev_Qw_decl = [];  prev_PI_decl = [];  prev_manifold_decl = [];

% Shut-in state of each well (decline) and field abandonment
well_shut    = false(n_wells,1);    % true = shut in for the rest of the run
shut_date    = repmat({''}, n_wells, 1);
shut_why     = repmat({''}, n_wells, 1);
abandon_step = 0;                   % step at which the field is abandoned (0 = never)
abandon_txt  = 'no';
Wc_ = [];                           % the cells of each well (shut-in BHP = their mean pressure)
for iw = 1:n_wells
    Wc_ = verticalWell(Wc_, G, G.rock, wellIJ(iw,1), wellIJ(iw,2), perf_layers, 'Type','bhp', ...
        'Val',100*barsa, 'Radius',.12*meter,'name',wellNames{iw},'compi',[0 1],'Skin',well_skin(iw));
end
well_cells = {Wc_.cells};
clear Wc_

for i_step = 1:n_timesteps
    
    dT = dT_array(i_step);
    abandon_now = false;     % set when every well is shut in at this step
    
    % =====================================================================
    % COUPLING: RATE-CONTROLLED PLATEAU + NETWORK FEASIBILITY CHECK
    % =====================================================================
    % The plateau is held by group rate control: wells are rate-constrained
    % (sum = field target), wellhead chokes absorb any excess pressure, and
    % the network is consulted to check feasibility.
    %
    %  PLATEAU (while feasible):
    %    - MRST runs the wells RATE-CONTROLLED at allocation alloc
    %      (sum(alloc) = Q_field, each <= 1.4 MMscm/d), so the field rate is
    %      exactly the target.
    %    - Network check: BHP (MRST) -> THP (VFP) -> manifold arrival Pm_i of
    %      each well (12 in flowline). With wellhead chokes the shared
    %      manifold sits at min(Pm_i) (weakest well fully open, the others
    %      choked down to it). Feasible if the trunkline delivers the total
    %      rate to the sink at or above the sink pressure.
    %    - If infeasible: shift allocation from the weakest-arrival well to
    %      wells with cap headroom (raises min(Pm_i)) and re-check, a few
    %      times. If still infeasible -> permanent switch to DECLINE.
    %
    %  DECLINE: tubing-head coupling (below); the sink pressure binds and the
    %  rates are a result.

    Lflow_m   = pipe_lengths * 1000;          % well->manifold flowline lengths [m]
    p_res_bar = mean(current_state.pressure)/barsa;
    did_plateau_step = false;
    plateau_probe_ok = false;    % a rate-controlled plateau attempt solved in this step

    if ~in_decline
        max_realloc = 6;         % allocation-shift attempts before declaring decline
        shift_frac  = 0.05;      % move 5% of a well's allocation per attempt
        for attempt = 1:max_realloc
            % --- rate-controlled MRST solve at the current allocation ---
            W = [];
            for iw = 1:n_wells        % well table, rateType ('grat' = gas rate, as INTERSECT)
                W = verticalWell(W, G, G.rock, wellIJ(iw,1), wellIJ(iw,2), perf_layers, 'Type', rateType, ...
                    'Val', -alloc(iw)/day(), 'Radius',.12*meter,'name',wellNames{iw},'compi',[0 1],'Skin',well_skin(iw));
            end
            schedule_step = simpleSchedule(dT, 'W', W, 'bc', []);
            plateau_solve_ok = true;
            try
                [~, states_try] = simulateScheduleAD(current_state, model, schedule_step);
            catch
                plateau_solve_ok = false;    % reservoir can no longer honour the rates
            end
            if ~plateau_solve_ok
                break;                        % -> decline
            end
            st = states_try{end};

            BHP_try = zeros(n_wells,1);  Qg_try = zeros(n_wells,1);  Qw_try = zeros(n_wells,1);
            for iw = 1:n_wells
                BHP_try(iw) = st.wellSol(iw).bhp/barsa;
                Qg_try(iw)  = max(0, -st.wellSol(iw).qGs*86400);
                Qw_try(iw)  = max(0, -st.wellSol(iw).qWs*86400);
            end
            % physically meaningful BHP required (rate control can drive BHP
            % to the solver floor when the reservoir can't deliver)
            if any(BHP_try < 30) || any(~isfinite(BHP_try))
                break;                        % -> decline
            end
            plateau_probe_ok = true;          % measured BHP at known rates (PI seed for a day-1 decline)

            % --- network feasibility: THP (VFP) -> flowline arrival -> sink ---
            Pm_try  = zeros(n_wells,1);
            THP_try = zeros(n_wells,1);
            for iw = 1:n_wells
                qwqg  = 0; if Qg_try(iw) > 1, qwqg = Qw_try(iw)/Qg_try(iw); end
                wgr_i = wgr_bbl(Qg_try(iw), qwqg);
                thp_i = calc_THP_from_BHP_vfp(BHP_try(iw), Qg_try(iw), wgr_i, VFP);
                if isnan(thp_i), thp_i = 1; end
                THP_try(iw) = thp_i;
                pm_i = flowline_THP_to_manifold(thp_i, Qg_try(iw)/1e6, wgr_i, Lflow_m(iw));
                if isnan(pm_i), pm_i = 1; end
                Pm_try(iw) = pm_i;
            end
            P_man_try = min(Pm_try);          % chokes: weakest arrival sets the node
            totQ_try  = sum(Qg_try);
            totQw_try = sum(Qw_try);
            wgr_f     = 0; if totQ_try > 1, wgr_f = min((totQw_try*6.29)/(totQ_try/28317),100); end
            sink_try  = calc_sink_from_manifold(P_man_try, max(totQ_try,1)/1e6, wgr_f, D_trunk);
            if isnan(sink_try), sink_try = 0; end

            if sink_try >= sink_P_floor - 1e-6
                % ---------- PLATEAU STEP ACCEPTED ----------
                last_state   = st;
                BHP_vec      = BHP_try;   THP_vec = THP_try;
                Q_gas_vec    = Qg_try;    Q_water_vec = Qw_try;
                total_Q_m3d  = totQ_try;  total_Qw_m3d = totQw_try;
                total_Q_MSm3d= total_Q_m3d/1e6;
                WGR          = wgr_f;
                if total_Q_m3d > 1
                    WGR_field = total_Qw_m3d/(total_Q_m3d/1e6);
                else
                    WGR_field = 0;
                end
                manifold_P    = P_man_try;
                sink_pressure = max(sink_try, sink_P_floor);
                plateau   = true;
                iteration = attempt;          % shows realloc effort on the panel
                did_plateau_step = true;
                break;
            end

            % --- infeasible: shift allocation from weakest arrival to wells
            %     with cap headroom, then retry ---
            [~, iw_weak] = min(Pm_try);
            headroom = well_cap - alloc;  headroom(iw_weak) = 0;
            if max(headroom) <= 1e3
                break;                        % nowhere to shift -> decline
            end
            d = min(shift_frac*alloc(iw_weak), max(headroom));
            if d <= 1e3
                break;
            end
            % give to the strongest-arrival well(s) with headroom
            [~, order] = sort(Pm_try, 'descend');
            remaining = d;
            for k = order(:)'
                if k == iw_weak, continue; end
                give = min(remaining, well_cap - alloc(k));
                alloc(k) = alloc(k) + give;
                remaining = remaining - give;
                if remaining <= 0, break; end
            end
            alloc(iw_weak) = alloc(iw_weak) - (d - max(remaining,0));
        end

        if ~did_plateau_step
            in_decline = true;
            fprintf('  >>> Step %d: plateau no longer feasible -> switching to DECLINE (network-controlled)\n', i_step);
        end
    end

    if ~did_plateau_step
    % =====================================================================
    % DECLINE: TUBING-HEAD COUPLING with a rate-consistent well solve
    % =====================================================================
    % The network hands each well a THP; the reservoir and the lift table
    % together set the rate. Each pass makes the BHP of a well consistent
    % with its rate:
    %
    %   per well, at the current THP, solve the scalar consistency
    %       Q = PI_loc * ( P_res - VFP_forward(Q, THP) )
    %   by bisection (table lookups only). PI_loc is the LOCAL deliverability
    %   slope measured from the immediately preceding MRST solve (seeded at
    %   the transition from the last plateau step's realized Q and BHP), so
    %   it is a true local derivative at the operating point - not a probe.
    %
    %   outer loop (damped):
    %     (a) per-well Q-consistent solve at THP_it  ->  BHP_set
    %     (b) one MRST solve (BHP-controlled)        ->  realized Q, BHP
    %         update PI_loc from realized (Q, BHP)
    %     (c) network: P_man = trunkline inlet for the sink floor at sum(Q);
    %         THP_i* = 12" flowline backward(P_man, Q_i, L_i)
    %     (d) THP_it <- THP_it + 0.5*(THP* - THP_it)
    %   Guards: per-well cap; if a pass overshoots the field target, RAISE
    %   the THPs instead of accepting it (decline can never exceed target).

    % ---- warm start from the previous step (or the last plateau state) ----
    % If the field enters DECLINE at the very first timestep (e.g. a very
    % small trunkline where the plateau is infeasible from day 1), there is
    % no recorded history yet - seed from initial/allocation conditions.
    if isempty(prev_THP_decl)
        if isempty(history.THP)
            % day-1 decline: seed from the plateau allocation and a nominal
            % THP just above the manifold the trunkline needs at that rate.
            q_seed  = alloc(:);                         % scm/d per well
            wgrf0   = 0;                                % ~dry at start
            Pman0   = calc_manifold_from_sink(sink_P_floor, max(sum(q_seed),1)/1e6, wgrf0, D_trunk);
            if isnan(Pman0), Pman0 = sink_P_floor + 20; end
            thp_seed = zeros(n_wells,1);
            for iw = 1:n_wells
                t_iw = flowline_manifold_to_THP(Pman0, q_seed(iw)/1e6, 0, Lflow_m(iw));
                if isnan(t_iw), t_iw = Pman0 + 5; end
                thp_seed(iw) = t_iw;
            end
            prev_THP_decl = thp_seed;
            prev_Q_decl   = q_seed;
            prev_Qw_decl  = zeros(n_wells,1);
            prev_PI_decl  = zeros(n_wells,1);
            for iw = 1:n_wells
                if plateau_probe_ok && Qg_try(iw) > 1e3 && p_res_bar - BHP_try(iw) > 0.05
                    % PI measured by this step's rate-controlled plateau attempt
                    prev_PI_decl(iw) = Qg_try(iw) / (p_res_bar - BHP_try(iw));
                else
                    b_iw = calc_BHP_from_THP_vfp(thp_seed(iw), q_seed(iw), 0, VFP);
                    dd   = max(p_res_bar - b_iw, 1.0);
                    prev_PI_decl(iw) = max(q_seed(iw), 1e3) / dd;
                end
            end
            manifold_P_seed = Pman0;
        else
            prev_THP_decl = history.THP(end,:)';
            prev_Q_decl   = history.Q_gas(end,:)';
            prev_Qw_decl  = history.Q_water(end,:)';
            % local deliverability slope from the last plateau step
            prev_PI_decl  = zeros(n_wells,1);
            for iw = 1:n_wells
                dd = max(p_res_bar - history.BHP(end,iw), 0.05);   % 0.05 bar
                prev_PI_decl(iw) = max(history.Q_gas(end,iw), 1e3) / dd;
            end
            manifold_P_seed = history.manifold_P(end);
        end
    else
        manifold_P_seed = prev_manifold_decl;
    end
    THP_it = prev_THP_decl;
    Q_it   = max(prev_Q_decl, 1e3);
    Qw_it  = max(prev_Qw_decl, 0);
    PI_loc = prev_PI_decl;

    n_outer  = 8;
    thp_tol  = 0.5;       % bar
    q_tol    = 5e-3;      % relative change in total rate
    manifold_P = manifold_P_seed;
    tot_prev_o = sum(Q_it);
    solve_ok = false;
    field_dead = false;      % no well can flow at this step
    tried_low_thp = false;   % one retry from the lowest network back-pressure
    outer = 0;

    BHP_vec     = zeros(n_wells,1);
    Q_gas_vec   = zeros(n_wells,1);
    Q_water_vec = zeros(n_wells,1);
    total_Q_m3d = tot_prev_o;  total_Qw_m3d = sum(Qw_it);  WGR = 0;
    last_net_bad = false;   % last network evaluation infeasible / above reservoir pressure
    dec_conv     = false;   % did the THP iteration converge?

    for outer = 1:n_outer
        % --- (a) per-well Q-consistent solve at the current THP ------------
        % f(Q) = Q - PI_loc*(P_res - VFPfwd(Q,THP)) is increasing in Q
        % (VFPfwd rises with Q), so bisection on Q is robust.
        BHP_set = zeros(n_wells,1);
        dead_it = well_shut;                     % wells shut in this iteration
        b0_dead = NaN(n_wells,1);                % BHP the lift table needs at its lowest rate
        for iw = 1:n_wells
            if well_shut(iw), BHP_set(iw) = p_res_bar; continue; end
            qwqg = 0; if Q_it(iw) > 1, qwqg = Qw_it(iw)/Q_it(iw); end
            wgr_i = wgr_bbl(max(Q_it(iw),1e3), qwqg);
            PIi = max(PI_loc(iw), 1);            % scm/d per bar
            Qlo = 0;  Qhi = well_cap;
            % if even Q->0 cannot flow (BHP needed >= P_res), the well is dead
            b0 = calc_BHP_from_THP_vfp(THP_it(iw), 1e3, wgr_i, VFP);
            if b0 >= p_res_bar - 0.5
                % it cannot flow against the network -> shut in
                dead_it(iw) = true;  b0_dead(iw) = b0;
                BHP_set(iw) = p_res_bar;
                continue;
            else
                for itq = 1:50
                    Qc = 0.5*(Qlo + Qhi);
                    Bc = calc_BHP_from_THP_vfp(THP_it(iw), max(Qc,1e3), wgr_i, VFP);
                    fQ = Qc - PIi*(p_res_bar - Bc);
                    if fQ > 0, Qhi = Qc; else, Qlo = Qc; end
                    if (Qhi - Qlo) < 1e2, break; end
                end
                Qc = 0.5*(Qlo + Qhi);
                Bc = calc_BHP_from_THP_vfp(THP_it(iw), max(Qc,1e3), wgr_i, VFP);
            end
            BHP_set(iw) = min(max(Bc, 25), p_res_bar - 0.5);
        end
        if all(dead_it)
            % Before the field is abandoned, retry once from the lowest
            % back-pressure the network can give (the warm-start THP can be too
            % high, e.g. on a first decline step); abandon only if the wells
            % cannot flow even there.
            if ~tried_low_thp && any(~well_shut) && outer < n_outer
                tried_low_thp = true;
                wgr_f0 = 0;
                if sum(Q_it) > 1, wgr_f0 = min((sum(Qw_it)*6.29)/(sum(Q_it)/28317), 100); end
                Pm_lo = min_manifold_pressure(sink_P_floor, wgr_f0, D_trunk);
                op_w  = ~well_shut;
                if any(THP_it(op_w) > Pm_lo + 0.5)
                    THP_it(op_w) = min(THP_it(op_w), Pm_lo);
                    continue;
                end
            end
            field_dead = true;                   % no well can flow -> abandoned (below)
            break;
        end

        % --- (b) one MRST solve, all wells BHP-controlled ------------------
        W = [];
        for iw = 1:n_wells
            W = verticalWell(W, G, G.rock, wellIJ(iw,1), wellIJ(iw,2), perf_layers, 'Type','bhp', ...
                'Val',BHP_set(iw)*barsa, 'Radius',.12*meter,'name',wellNames{iw}, ...
                'compi',[0 1],'Skin',well_skin(iw));
        end
        for iw = find(dead_it(:)')
            W(iw).status = false;                % shut in
        end
        schedule_step = simpleSchedule(dT, 'W', W, 'bc', []);
        try
            [~, states_step] = simulateScheduleAD(current_state, model, schedule_step);
        catch ME
            fprintf('[ERROR at step %d, outer %d]: %s\n', i_step, outer, ME.message);
            break;
        end
        last_state = states_step{end};
        for iw = 1:n_wells
            if dead_it(iw)                       % shut in - no flow, BHP = pressure of its cells
                BHP_vec(iw) = mean(last_state.pressure(well_cells{iw}))/barsa;
                Q_gas_vec(iw) = 0;  Q_water_vec(iw) = 0;
                continue;
            end
            BHP_vec(iw)     = last_state.wellSol(iw).bhp/barsa;
            Q_gas_vec(iw)   = max(0, -last_state.wellSol(iw).qGs*86400);
            Q_water_vec(iw) = max(0, -last_state.wellSol(iw).qWs*86400);
        end
        solve_ok = true;
        total_Q_m3d  = sum(Q_gas_vec);
        total_Qw_m3d = sum(Q_water_vec);
        WGR = 0; if total_Q_m3d > 1, WGR = min((total_Qw_m3d*6.29)/(total_Q_m3d/28317), 100); end

        % update local deliverability slope from the realized solve
        for iw = 1:n_wells
            dd = p_res_bar - BHP_vec(iw);
            if dd > 0.05 && Q_gas_vec(iw) > 1e3      % 0.05 bar
                PI_loc(iw) = Q_gas_vec(iw) / dd;
            end
        end

        % --- guard: decline must never exceed the field target -------------
        if total_Q_m3d > Q_field_target*1.02
            last_net_bad = false;             % normal over-target pass (choked later)
            THP_it = THP_it + 10;             % raise backpressure, do not accept
            Q_it   = Q_gas_vec;  Qw_it = Q_water_vec;
            tot_prev_o = total_Q_m3d;
            continue;
        end

        % --- (c) network update at the REALIZED rates -----------------------
        P_man_req = calc_manifold_from_sink(sink_P_floor, max(total_Q_m3d,1)/1e6, WGR, D_trunk);
        last_net_bad = isnan(P_man_req) || P_man_req >= p_res_bar - 1;
        if isnan(P_man_req), P_man_req = manifold_P; end
        THP_new = zeros(n_wells,1);
        for iw = 1:n_wells
            qwqg = 0; if Q_gas_vec(iw) > 1, qwqg = Q_water_vec(iw)/Q_gas_vec(iw); end
            wgr_i = wgr_bbl(Q_gas_vec(iw), qwqg);
            t_iw = flowline_manifold_to_THP(P_man_req, Q_gas_vec(iw)/1e6, wgr_i, Lflow_m(iw));
            if isnan(t_iw), t_iw = THP_it(iw); end
            THP_new(iw) = t_iw;
        end

        conv_thp = max(abs(THP_new - THP_it)) < thp_tol;
        conv_q   = abs(total_Q_m3d - tot_prev_o)/max(tot_prev_o,1) < q_tol;
        manifold_P = P_man_req;
        Q_it  = Q_gas_vec;
        Qw_it = Q_water_vec;
        if conv_thp && conv_q && outer > 1
            THP_it = THP_new;
            dec_conv = true;
            break;
        end
        THP_it = THP_it + 0.5*(THP_new - THP_it);   % (d) damped THP update
        tot_prev_o = total_Q_m3d;
    end

    if field_dead
        % Every well is shut in (none can flow against the network, or
        % all were shut before) -> the field is abandoned. This step is
        % written with zero rates and the run ends after it.
        abandon_now  = true;
        abandon_step = i_step;
        d_start = datestr(sim_start_dt + days(sum(dT_array(1:i_step-1))/86400), 'yyyy-mm-dd');
        for iw = 1:n_wells
            if ~well_shut(iw)
                well_shut(iw) = true;  shut_date{iw} = d_start;
                shut_why{iw}  = 'cannot flow against the network';
            end
        end
        last_state  = current_state;             % no flow in this step
        Q_gas_vec   = zeros(n_wells,1);  Q_water_vec = zeros(n_wells,1);
        for iw = 1:n_wells
            BHP_vec(iw) = mean(current_state.pressure(well_cells{iw}))/barsa;
        end
        total_Q_m3d = 0;  total_Qw_m3d = 0;  WGR = 0;
        manifold_P  = NaN;
        solve_ok    = true;
        abandon_txt = d_start;
        if any(isfinite(b0_dead))
            fprintf(['  [abandon] step %d (%s): no well can flow against the network ' ...
                     '(P_res %.2f bar; at THP %.1f bar the lift table needs %.2f bar even at its lowest rate) -> field abandoned\n'], ...
                    i_step, d_start, p_res_bar, min(THP_it(isfinite(b0_dead))), min(b0_dead(isfinite(b0_dead))));
        else
            fprintf('  [abandon] step %d (%s): every well is shut in -> field abandoned (P_res %.2f bar)\n', ...
                    i_step, d_start, p_res_bar);
        end
        THP_it = NaN(n_wells,1);                 % no THP without flow
    end
    if ~solve_ok
        break;   % hard MRST failure: abandon the run cleanly
    end

    % =====================================================================
    % RATE LIMITS IN DECLINE (per-well cap and field plateau rate)
    % The THP-coupled decline solve lets each well flow what the network
    % allows. Right after a plateau (e.g. when compression has just raised
    % the network capacity) that can be MORE than the plateau rate or a
    % well's 1.4 MMscm/d cap. Then the wellhead chokes take the field back
    % to the limits: each well's rate is cut in proportion to what the
    % network gave it (never above that value or the cap), and the step is
    % re-solved with the wells rate-controlled at those rates.
    % =====================================================================
    choked = false;
    if total_Q_m3d > Q_field_target*(1 + 1e-3) || any(Q_gas_vec > well_cap*(1 + 1e-3))
        q_ch = choke_split(Q_gas_vec, min(Q_field_target, sum(min(Q_gas_vec, well_cap))), well_cap);
        W = [];
        for iw = 1:n_wells
            W = verticalWell(W, G, G.rock, wellIJ(iw,1), wellIJ(iw,2), perf_layers, 'Type', rateType, ...
                'Val', -q_ch(iw)/day(), 'Radius',.12*meter,'name',wellNames{iw}, ...
                'compi',[0 1],'Skin',well_skin(iw));
        end
        for iw = find(dead_it(:)')
            W(iw).status = false;                % shut-in wells stay shut
        end
        schedule_step = simpleSchedule(dT, 'W', W, 'bc', []);
        try
            [~, states_ch] = simulateScheduleAD(current_state, model, schedule_step);
            st_ch = states_ch{end};
            BHP_ch = zeros(n_wells,1);  Qg_ch = zeros(n_wells,1);  Qw_ch = zeros(n_wells,1);
            for iw = 1:n_wells
                BHP_ch(iw) = st_ch.wellSol(iw).bhp/barsa;
                Qg_ch(iw)  = max(0, -st_ch.wellSol(iw).qGs*86400);
                Qw_ch(iw)  = max(0, -st_ch.wellSol(iw).qWs*86400);
            end
            for iw = find(dead_it(:)')           % shut in
                BHP_ch(iw) = mean(st_ch.pressure(well_cells{iw}))/barsa;  Qg_ch(iw) = 0;  Qw_ch(iw) = 0;
            end
            if all(isfinite(BHP_ch)) && all(BHP_ch >= 30)
                % network check as on plateau: THP (VFP) -> flowline arrival;
                % the weakest arrival sets the manifold, the others are choked
                THP_ch = zeros(n_wells,1);  Pm_ch = zeros(n_wells,1);
                for iw = 1:n_wells
                    qwqg  = 0; if Qg_ch(iw) > 1, qwqg = Qw_ch(iw)/Qg_ch(iw); end
                    wgr_i = wgr_bbl(Qg_ch(iw), qwqg);
                    thp_i = calc_THP_from_BHP_vfp(BHP_ch(iw), Qg_ch(iw), wgr_i, VFP);
                    if isnan(thp_i), thp_i = 1; end
                    THP_ch(iw) = thp_i;
                    pm_i = flowline_THP_to_manifold(thp_i, Qg_ch(iw)/1e6, wgr_i, Lflow_m(iw));
                    if isnan(pm_i), pm_i = 1; end
                    Pm_ch(iw) = pm_i;
                end
                n_choked = n_choked + 1;
                if n_choked <= 5
                    fprintf(['  [limits] step %d: network allowed %.2f MMscm/d (max well %.2f) -> ' ...
                             'choked back to %.2f MMscm/d (max well %.2f)\n'], i_step, ...
                             total_Q_m3d/1e6, max(Q_gas_vec)/1e6, sum(Qg_ch)/1e6, max(Qg_ch)/1e6);
                end
                last_state   = st_ch;
                BHP_vec      = BHP_ch;   Q_gas_vec = Qg_ch;   Q_water_vec = Qw_ch;
                total_Q_m3d  = sum(Qg_ch);
                total_Qw_m3d = sum(Qw_ch);
                WGR = 0; if total_Q_m3d > 1, WGR = min((total_Qw_m3d*6.29)/(total_Q_m3d/28317), 100); end
                manifold_P   = min(Pm_ch);
                choked       = true;
            end
        catch
            % rate-controlled re-solve failed: keep the decline result
        end
        if ~choked
            fprintf('  [limits] step %d: could not choke back to the limits - decline result kept\n', i_step);
        end
    end

    % ---- Overloaded-trunkline fallback (direct search on the manifold pressure) ----
    % Is the final state of this step consistent with the trunkline?
    %  reason 1: the wells died while the reservoir can still flow;
    %  reason 2: the last network evaluation was infeasible (no manifold
    %            pressure, or one at/above the reservoir pressure);
    %  reason 3: choked back to the limits, but the trunkline cannot carry
    %            the choked rate with the manifold pressure the wells deliver;
    %  reason 4: the THP iteration did not settle and the wells cannot
    %            deliver the realized rates against the manifold pressure the
    %            trunkline needs (VFP + flowline arrival too low).
    net_bad_final = false;  fb_reason = 0;
    if solve_ok && ~abandon_now
        if choked
            Preq_ch = calc_manifold_from_sink(sink_P_floor, max(total_Q_m3d,1)/1e6, WGR, D_trunk);
            if isnan(Preq_ch) || Preq_ch > manifold_P + 2
                net_bad_final = true;  fb_reason = 3;
            end
        else
            if total_Q_m3d < 1e3 && p_res_bar > sink_P_floor + 30
                net_bad_final = true;  fb_reason = 1;
            elseif last_net_bad
                net_bad_final = true;  fb_reason = 2;
            elseif ~dec_conv && total_Q_m3d > 1e3
                Pm_arr = Inf;
                for iw = 1:n_wells
                    if Q_gas_vec(iw) <= 1e3, continue; end
                    qwqg  = Q_water_vec(iw)/Q_gas_vec(iw);
                    wgr_i = wgr_bbl(Q_gas_vec(iw), qwqg);
                    thp_i = calc_THP_from_BHP_vfp(BHP_vec(iw), Q_gas_vec(iw), wgr_i, VFP);
                    pm_i  = NaN;
                    if ~isnan(thp_i), pm_i = flowline_THP_to_manifold(thp_i, Q_gas_vec(iw)/1e6, wgr_i, Lflow_m(iw)); end
                    if isnan(pm_i), pm_i = 1; end
                    Pm_arr = min(Pm_arr, pm_i);
                end
                if Pm_arr < manifold_P - max(5, 0.03*manifold_P)
                    net_bad_final = true;  fb_reason = 4;
                end
            end
        end
    end
    if net_bad_final
        try
            PIb  = max(PI_loc, 1);
            PIb(dead_it) = 0;                    % shut-in wells take no part
            qwr  = zeros(n_wells,1);
            for iw = 1:n_wells
                if Q_it(iw) > 1, qwr(iw) = Qw_it(iw)/Q_it(iw);
                elseif ~isempty(history.Q_gas) && history.Q_gas(end,iw) > 1
                    qwr(iw) = history.Q_water(end,iw)/history.Q_gas(end,iw);
                end
            end
            wgr_f = 0;
            qg_ref = PIb .* max(p_res_bar - sink_P_floor, 1);
            if sum(qg_ref) > 1, wgr_f = min((sum(qwr.*qg_ref)*6.29)/(sum(qg_ref)/28317), 100); end
            fb_ok = false;  fb_err = '';  fb_np = 0;
            for fb_pass = 1:2
                % (a) bisection on the manifold pressure: lowest Pm at which the
                %     trunkline can carry what the wells deliver against Pm
                Plo = sink_P_floor + 0.5;  Phi = p_res_bar - 0.5;
                Pm_b = NaN;  Qd_b = zeros(n_wells,1);
                for itb = 1:40
                    Pm_t = 0.5*(Plo + Phi);
                    [Qt_b, Qe_b] = deal_total_rate(Pm_t, PIb, p_res_bar*ones(n_wells,1), qwr, ...
                                                   Lflow_m, well_cap, n_wells, VFP);
                    Preq_b = calc_manifold_from_sink(sink_P_floor, max(min(Qt_b, Q_field_target),1)/1e6, wgr_f, D_trunk);
                    if isnan(Preq_b) || Preq_b > Pm_t
                        Plo = Pm_t;                              % line cannot carry it: raise Pm
                    else
                        Phi = Pm_t;  Pm_b = Pm_t;  Qd_b = Qe_b;  % feasible: try a lower Pm
                    end
                    if Phi - Plo < 0.2, break; end
                end
                if isnan(Pm_b) || sum(Qd_b) <= 1e3, break; end
                if sum(Qd_b) > Q_field_target
                    Qd_b = choke_split(Qd_b, Q_field_target, well_cap);
                end
                % (b) one MRST solve with the wells rate-controlled at those rates
                W = [];
                for iw = 1:n_wells
                    W = verticalWell(W, G, G.rock, wellIJ(iw,1), wellIJ(iw,2), perf_layers, 'Type', rateType, ...
                        'Val', -Qd_b(iw)/day(), 'Radius',.12*meter,'name',wellNames{iw}, ...
                        'compi',[0 1],'Skin',well_skin(iw));
                end
                for iw = find(dead_it(:)')
                    W(iw).status = false;        % shut in
                end
                try
                    [~, states_fb] = simulateScheduleAD(current_state, model, simpleSchedule(dT, 'W', W, 'bc', []));
                catch ME_mrst
                    fb_err = ME_mrst.message;  break;      % keep an earlier accepted pass, if any
                end
                st_fb = states_fb{end};
                BHP_p = zeros(n_wells,1);  Qg_p = BHP_p;  Qw_p = BHP_p;
                for iw = 1:n_wells
                    BHP_p(iw) = st_fb.wellSol(iw).bhp/barsa;
                    Qg_p(iw)  = max(0, -st_fb.wellSol(iw).qGs*86400);
                    Qw_p(iw)  = max(0, -st_fb.wellSol(iw).qWs*86400);
                end
                for iw = find(dead_it(:)')       % shut in
                    BHP_p(iw) = mean(st_fb.pressure(well_cells{iw}))/barsa;  Qg_p(iw) = 0;  Qw_p(iw) = 0;
                end
                if ~(all(isfinite(BHP_p)) && all(BHP_p >= 25)), break; end
                fb_ok = true;  fb_np = fb_pass;
                st_acc = st_fb;  BHP_fb = BHP_p;  Qg_fb = Qg_p;  Qw_fb = Qw_p;  Pm_acc = Pm_b;
                % (c) the PIs MRST realized; a second pass if they differ by > 5 %
                PI_new = PIb;
                for iw = 1:n_wells
                    dd = p_res_bar - BHP_p(iw);
                    if dd > 0.05 && Qg_p(iw) > 1e3, PI_new(iw) = Qg_p(iw)/dd; end
                end
                op_w = ~dead_it;                 % open wells only
                if max(abs(PI_new(op_w) - PIb(op_w))./PIb(op_w)) < 0.05, break; end
                PIb = max(PI_new, 1);  PIb(dead_it) = 0;
            end
            if fb_ok
                last_state  = st_acc;
                BHP_vec     = BHP_fb;  Q_gas_vec = Qg_fb;  Q_water_vec = Qw_fb;
                total_Q_m3d = sum(Qg_fb);  total_Qw_m3d = sum(Qw_fb);
                WGR = 0; if total_Q_m3d > 1, WGR = min((total_Qw_m3d*6.29)/(total_Q_m3d/28317), 100); end
                Pm_chk = calc_manifold_from_sink(sink_P_floor, max(total_Q_m3d,1)/1e6, WGR, D_trunk);
                if isnan(Pm_chk), Pm_chk = Pm_acc; end
                manifold_P = Pm_chk;
                for iw = 1:n_wells
                    dd = p_res_bar - BHP_fb(iw);
                    if dd > 0.05 && Qg_fb(iw) > 1e3, PI_loc(iw) = Qg_fb(iw)/dd; end
                    qwqg = 0; if Qg_fb(iw) > 1, qwqg = Qw_fb(iw)/Qg_fb(iw); end
                    t_iw = flowline_manifold_to_THP(manifold_P, Qg_fb(iw)/1e6, wgr_bbl(Qg_fb(iw), qwqg), Lflow_m(iw));
                    if isnan(t_iw), t_iw = manifold_P + 5; end
                    THP_it(iw) = t_iw;
                end
                Q_it = Qg_fb;  Qw_it = Qw_fb;
                choked = false;   % THP_vec below = THP_it from this solve
                n_net_fb = n_net_fb + 1;
                n_fb_reason(fb_reason) = n_fb_reason(fb_reason) + 1;
                if n_net_fb <= 5
                    fb_txt = {'wells dead', 'trunkline requirement infeasible', ...
                              'choked rate above trunkline capacity', 'iteration unsettled, wells cannot deliver'};
                    fprintf(['  [network] step %d: %s -> manifold-pressure bisection (%d pass): ' ...
                             'Pm %.1f bar, %.2f MMscm/d\n'], i_step, fb_txt{fb_reason}, fb_np, manifold_P, total_Q_m3d/1e6);
                end
            elseif ~isempty(fb_err)
                fprintf('  [network] step %d: fallback MRST solve failed (%s) - decline result kept\n', i_step, fb_err);
            end
        catch ME_fb
            fprintf('  [network] step %d: fallback failed (%s) - decline result kept\n', i_step, ME_fb.message);
        end
    end

    % Check: in decline the wells are fully open, so each producing well's
    % arrival pressure (lift table + flowline at its realized BHP and rates)
    % should equal the manifold pressure. Count the steps where it does not.
    if ~choked && total_Q_m3d > 1e3
        dev_max = 0;
        for iw = 1:n_wells
            if Q_gas_vec(iw) <= 1e3, continue; end
            wgr_i = wgr_bbl(Q_gas_vec(iw), Q_water_vec(iw)/Q_gas_vec(iw));
            thp_i = calc_THP_from_BHP_vfp(BHP_vec(iw), Q_gas_vec(iw), wgr_i, VFP);
            if isnan(thp_i), continue; end
            pm_i = flowline_THP_to_manifold(thp_i, Q_gas_vec(iw)/1e6, wgr_i, Lflow_m(iw));
            if ~isnan(pm_i), dev_max = max(dev_max, abs(pm_i - manifold_P)); end
        end
        arrival_dev_max = max(arrival_dev_max, dev_max);
        if dev_max > max(5, 0.03*manifold_P)
            n_decl_offbal = n_decl_offbal + 1;
            if n_decl_offbal <= 5
                fprintf('  [check] step %d: a well arrival differs from the manifold by %.1f bar\n', i_step, dev_max);
            end
        end
    end

    % A well that could not flow in the last iteration is shut in from
    % now on; an open well below q_min_well is shut in from the next step.
    if ~abandon_now
        for iw = 1:n_wells
            if well_shut(iw), continue; end
            why = '';
            if dead_it(iw)
                why = 'cannot flow against the network';
                d_sh = datestr(sim_start_dt + days(sum(dT_array(1:i_step-1))/86400), 'yyyy-mm-dd');
            elseif Q_gas_vec(iw) < q_min_well*1e6
                why = sprintf('gas rate %.3f MMscm/d below %.2f', Q_gas_vec(iw)/1e6, q_min_well);
                d_sh = datestr(sim_start_dt + days(sum(dT_array(1:i_step))/86400), 'yyyy-mm-dd');
            end
            if ~isempty(why)
                well_shut(iw) = true;  shut_date{iw} = d_sh;  shut_why{iw} = why;
                fprintf('  [shut-in] step %d: %s %s -> shut in from %s (P_res %.2f bar)\n', ...
                        i_step, wellNames{iw}, why, d_sh, p_res_bar);
            end
        end
    end

    THP_vec = THP_it;
    if choked, THP_vec = THP_ch; end
    THP_vec(dead_it) = NaN;                      % no THP for a shut-in well
    total_Q_MSm3d = total_Q_m3d/1e6;
    if total_Q_m3d > 1
        WGR_field = total_Qw_m3d/(total_Q_m3d/1e6);
    else
        WGR_field = 0;
    end
    if abandon_now
        sink_calc = sink_P_floor;                % no flow
    else
        sink_calc = calc_sink_from_manifold(manifold_P, max(total_Q_m3d,1)/1e6, WGR, D_trunk);
    end
    if isnan(sink_calc), sink_calc = sink_P_floor; end
    sink_pressure = max(sink_calc, sink_P_floor);

    % carry the converged state as next step's warm start
    prev_THP_decl = THP_it;
    prev_Q_decl   = Q_it;
    prev_Qw_decl  = Qw_it;
    prev_PI_decl  = PI_loc;
    prev_manifold_decl = manifold_P;

    plateau   = choked;       % choked back to the plateau rate counts as plateau
    if choked && total_Q_m3d < Q_field_target*0.995
        plateau = false;      % only the per-well cap bound: still a decline step
    end
    iteration = outer;        % convergence panel: outer THP iterations
    end   % <-- end of "if ~did_plateau_step" (decline branch)

    % =====================================================================
    % UPDATE STATE for next timestep
    % =====================================================================
    
    current_state = last_state;  % Carries pressure & saturation forward
    
    % =====================================================================
    % Remaining gas in place
    % =====================================================================
    
    p_avg = mean(current_state.pressure);
    pvv_current = pv * fluid.pvMultR(p_avg);
    sG_avg = mean(current_state.s(:,2));
    rhoG_current = fluid.bG(p_avg);
    RGIP_current = pvv_current * sG_avg * rhoG_current;
    avg_res_pressure_bar = p_avg / barsa;
    
    % =====================================================================
    % Record history
    % =====================================================================
    
    % "Rate fraction" = total field gas rate relative to the plateau target.
    rate_fraction = total_Q_m3d / max(Q_field_target, 1);
    
    time_days = sum(dT_array(1:i_step)) / 86400;
    history.time_days(end+1) = time_days;
    history.time_years(end+1) = time_days / 365;
    history.BHP(end+1,:) = BHP_vec';
    history.THP(end+1,:) = THP_vec';
    history.Q_gas(end+1,:) = Q_gas_vec';
    history.Q_water(end+1,:) = Q_water_vec';
    history.manifold_P(end+1) = manifold_P;
    history.sink_P(end+1) = sink_pressure;
    history.rate_scaling(end+1) = rate_fraction;
    history.RGIP(end+1) = RGIP_current;
    history.avg_res_pressure(end+1) = avg_res_pressure_bar;
    history.iterations(end+1) = iteration;
    history.WGR_field(end+1) = WGR_field;
    history.sink_P_floor(end+1) = sink_P_floor;
    history.plateau(end+1) = plateau;

    % Trunkline profile every tp_every_years (and at the last step):
    % the same pipeline_engine as the network solve, at this step's manifold
    % pressure and field rates, sampled every tp_dx_m metres.
    t_prev_days = time_days - dT/86400;
    if abandon_now && numel(history.time_days) >= 2
        % profile at the last flowing step (the abandonment step has no flow)
        k_l = numel(history.time_days) - 1;
        if isempty(TPc) || TPc{end}.step ~= k_l
            qg_l = sum(history.Q_gas(k_l,:))/1e6;  qw_l = sum(history.Q_water(k_l,:));
            wgr_l = 0;  if qg_l > 0, wgr_l = min((qw_l*6.29)/(qg_l*1e6/28317), 100); end
            if qg_l > 0
                prof = trunk_profile(history.manifold_P(k_l), qg_l, wgr_l, D_trunk, tp_dx_m);
                prof.date  = sim_start_dt + days(round(history.time_days(k_l)));
                prof.years = history.time_days(k_l)/365.2425;
                prof.step  = k_l;
                if history.plateau(k_l), prof.phase = 'Plateau'; else, prof.phase = 'Decline'; end
                prof.floor = sink_P_floor;
                prof.Qg_field_MMscmd = qg_l;
                TPc{end+1} = prof; %#ok<AGROW>
            end
        end
    end
    if ~abandon_now && (floor(time_days/tp_every_days + 1e-6) > floor(t_prev_days/tp_every_days + 1e-6) || i_step == n_timesteps)
        wgr_tp = 0;
        if total_Q_m3d > 1, wgr_tp = min((total_Qw_m3d*6.29)/(total_Q_m3d/28317), 100); end
        prof = trunk_profile(manifold_P, total_Q_m3d/1e6, wgr_tp, D_trunk, tp_dx_m);
        prof.date  = sim_start_dt + days(round(time_days));
        prof.years = time_days/365.2425;
        prof.step  = i_step;
        if plateau, prof.phase = 'Plateau'; else, prof.phase = 'Decline'; end
        prof.floor = sink_P_floor;
        prof.Qg_field_MMscmd = total_Q_m3d/1e6;
        TPc{end+1} = prof; %#ok<AGROW>
    end
    
    % Progress output
    if mod(i_step, 12) == 1 || i_step <= 5 || abandon_now
        if plateau, phase_str = 'PLATEAU'; else, phase_str = 'DECLINE'; end
        fprintf('Step %3d/%d | %s (%.2f yr) | %s | Q=%.2fM | Pman=%.1f | Sink=%.1f | P_res=%.2f | Qfrac=%.2f\n', ...
            i_step, n_timesteps, datestr(sim_start_dt + days(time_days), 'dd-mmm-yyyy'), ...
            time_days/365, phase_str, ...
            total_Q_m3d/1e6, manifold_P, sink_pressure, ...
            avg_res_pressure_bar, rate_fraction);
    end
    
    % =====================================================================
    % LIVE PLOT UPDATE (optional; its time is reported separately)
    % =====================================================================
    if live_plots
    t_plot0 = tic;
    tv = sim_start_dt + days(history.time_days);   % calendar dates on x
    
    set(h_totalQ, 'XData', tv, 'YData', sum(history.Q_gas,2)/1e6);
    
    for iw = 1:n_wells
        set(h_perwellQ(iw), 'XData', tv, 'YData', history.Q_gas(:,iw)/1e6);  % panel 1
        set(h_perwellW(iw), 'XData', tv, 'YData', history.Q_water(:,iw));    % panel 2 (water)
        set(h_bhp(iw), 'XData', tv, 'YData', history.BHP(:,iw));             % panel 3 BHP
        set(h_thp(iw), 'XData', tv, 'YData', history.THP(:,iw));             % panel 4 THP
    end
    
    set(h_manifold, 'XData', tv, 'YData', history.manifold_P);      % panel 6
    set(h_rgip, 'XData', tv, 'YData', history.RGIP/1e9);            % panel 7
    
    recovery_live = 100*(igip - history.RGIP)/igip;
    set(h_recovery, 'XData', tv, 'YData', recovery_live);          % panel 8
    
    set(h_netP_bhp, 'XData', tv, 'YData', mean(history.BHP,2));    % panel 9
    set(h_netP_thp, 'XData', tv, 'YData', mean(history.THP,2));
    set(h_netP_mfd, 'XData', tv, 'YData', history.manifold_P);
    set(h_netP_sink, 'XData', tv, 'YData', history.sink_P);
    
    set(h_wgr, 'XData', tv, 'YData', history.WGR_field);           % panel 10
    set(h_sink, 'XData', tv, 'YData', history.sink_P);             % panel 11
    set(h_sinkfloor, 'XData', tv, 'YData', history.sink_P_floor);
    set(h_iter, 'XData', tv, 'YData', history.iterations);         % panel 12
    
    % Force fully dynamic x AND y limits on every panel (auto-rescale to
    % whatever data exists so far). Guard against the degenerate 1-point /
    % constant-data case where MATLAB would otherwise warn on equal limits.
    for ia = 1:numel(axh)
        if isgraphics(axh(ia))
            axis(axh(ia), 'tight');               % shrink-wrap to data
            xl = xlim(axh(ia));  yl = ylim(axh(ia));
            if diff(xl) <= 0, xlim(axh(ia), xl(1) + [-1 1]); end
            if diff(yl) <= 0, ylim(axh(ia), yl(1) + [-1 1]); end
            % small y padding so traces aren't glued to the box edges
            yl = ylim(axh(ia));
            ylim(axh(ia), yl + 0.05*diff(yl)*[-1 1]);
        end
    end
    
    sgtitle(sprintf('D=%g in | Step %d / %d  (t = %.2f years, %s)', D_trunk, i_step, n_timesteps, ...
        time_days/365, datestr(sim_start_dt + days(time_days), 'dd-mmm-yyyy')), ...
        'FontWeight', 'bold');
    
    drawnow limitrate;
    plot_time_s = plot_time_s + toc(t_plot0);
    end   % live_plots
    if abandon_now, break; end   % field abandoned -> end of this run
end
run_time_s = toc(t_run);

fprintf('\n✓ Simulation complete!\n\n');

%% TRUNKLINE AT EVERY STEP - liquid inventory, largest hold-up and
% mixture velocity / API RP 14E erosional velocity (no-slip density, C = 100)
% along the whole line, from trunk_profile at that step's manifold pressure.
nH = numel(history.time_days);
TL_vratio = NaN(nH,1);  TL_inv = NaN(nH,1);  TL_hlmax = NaN(nH,1);
for k = 1:nH
    qg_k = sum(history.Q_gas(k,:))/1e6;   qw_k = sum(history.Q_water(k,:));
    if ~(qg_k > 0), continue; end
    wgr_k = min((qw_k*6.29)/(qg_k*1e6/28317), 100);
    S_k = trunk_profile(history.manifold_P(k), qg_k, wgr_k, D_trunk, tp_dx_m);
    TL_vratio(k) = nanmax_(S_k.vm ./ S_k.v_eros);
    TL_inv(k)    = S_k.liquid_inventory_m3;
    TL_hlmax(k)  = nanmax_(S_k.Hl);
end
time_vec = sim_start_dt + days(history.time_days);   % calendar dates
recovery = 100*(igip - history.RGIP)/igip;           % from the average pressure and saturation
cum_gas  = cumsum(sum(history.Q_gas, 2)   .* dT_array(1:nH)/day);   % sm3
cum_wat  = cumsum(sum(history.Q_water, 2) .* dT_array(1:nH)/day);   % sm3
RF_cum   = 100*cum_gas/igip;                                         % % of IGIP (exact)
ip = find(history.rate_scaling >= 0.995, 1, 'last');
if isempty(ip), plateau_end_txt = 'none'; plateau_yrs = 0;
else
    plateau_end_txt = datestr(datenum(startYear_input,1,1) + history.time_days(ip), 'yyyy-mm-dd');
    plateau_yrs = history.time_days(ip)/365.2425;
end
[vr_max, i_vr] = max(TL_vratio);  [inv_max, i_inv] = max(TL_inv);
fprintf('[PLATEAU] %.2f MMscm/d to %s (%.2f yr)\n', Q_field_target/1e6, plateau_end_txt, plateau_yrs);
fprintf('[NETWORK] decline steps %d; choked back to the rate limits %d; manifold-pressure fallback %d (dead %d, infeasible %d, choked above capacity %d, unsettled %d)\n', ...
    sum(history.plateau == 0), n_choked, n_net_fb, n_fb_reason);
fprintf('[CHECK] decline: largest |well arrival - manifold| %.2f bar; steps above max(5 bar, 3%%): %d\n', arrival_dev_max, n_decl_offbal);
fprintf('[TRUNKLINE] max velocity / erosional velocity (no-slip) %.2f (step %d); max liquid inventory %.0f m3 (step %d)\n', ...
    vr_max, i_vr, inv_max, i_inv);
fprintf('[RESULT] cum gas %.3f Gscm (RF %.2f%%), cum water %.0f sm3 at the end\n', cum_gas(end)/1e9, RF_cum(end), cum_wat(end));
if all(well_shut) && abandon_step == 0                       % all shut in at the last step
    sd_ = sort(shut_date);  abandon_txt = sd_{end};
end
shut_list_txt = 'none';
if any(well_shut)
    ks = find(well_shut);
    shut_list_txt = strjoin(arrayfun(@(k) sprintf('%s %s (%s)', wellNames{k}, shut_date{k}, shut_why{k}), ...
                            ks(:)', 'UniformOutput', false), '; ');
end
fprintf('[SHUT-IN] %d of %d wells shut in (q_min %.2f MMscm/d); field abandoned: %s\n', ...
    sum(well_shut), n_wells, q_min_well, abandon_txt);
fprintf('[TIME] run %.0f s (live figure %.0f s, simulation %.0f s)\n\n', run_time_s, plot_time_s, run_time_s - plot_time_s);

%% SUMMARY
fprintf('═══════════════════════════════════════════════════════════\n');
fprintf('SUMMARY\n');
fprintf('═══════════════════════════════════════════════════════════\n');
fprintf('  BHP: Initial=%.1f, Final=%.1f bar (change: %.1f)\n', ...
    mean(history.BHP(1,:)), mean(history.BHP(end,:)), ...
    mean(history.BHP(1,:)) - mean(history.BHP(end,:)));
fprintf('  Reservoir P: %.1f → %.1f bar\n', ...
    history.avg_res_pressure(1), history.avg_res_pressure(end));
fprintf('  RGIP: %.4e → %.4e scm\n', history.RGIP(1), history.RGIP(end));
fprintf('  Recovery: %.2f%%\n\n', 100*(igip - history.RGIP(end))/igip);

%% PLOTS (FINAL STATIC SUMMARY - separate from live figure)
if final_plots
figure('Name', sprintf('FINAL SUMMARY - %s', case_tag), 'NumberTitle', 'off', ...
    'Position', [150 50 1700 1100]);
set(gcf, 'Color', 'white');

colors = lines(n_wells);
names = wellNames;

% Plot 1: Per-well GAS rate (code solid vs IAM dashed)
subplot(3, 4, 1); hold on; grid on;
for iw = 1:n_wells
    plot(time_vec, history.Q_gas(:,iw)/1e6, '-', 'LineWidth', 2, ...
        'Color', colors(iw,:), 'DisplayName', names{iw});
end
if have_iam
    for iw = 1:n_iam
        plot(iam_dates, IAMcmp.Gas(:,iw)/1e6, '--', 'LineWidth', 1.3, ...
            'Color', colors(iw,:), 'HandleVisibility','off');
    end
end
xlabel('Date'); ylabel('Rate (MMscm/d)');
title('Per-Well Gas: code (—) vs IAM (– –)'); legend('Location','best'); axis tight;

% Plot 2: Per-well WATER rate (code solid vs IAM dashed)
subplot(3, 4, 2); hold on; grid on;
for iw = 1:n_wells
    plot(time_vec, history.Q_water(:,iw), '-', 'LineWidth', 2, ...
        'Color', colors(iw,:), 'DisplayName', names{iw});
end
if have_iam
    for iw = 1:n_iam
        plot(iam_dates, IAMcmp.Water(:,iw), '--', 'LineWidth', 1.3, ...
            'Color', colors(iw,:), 'HandleVisibility','off');
    end
end
xlabel('Date'); ylabel('Water rate (m^3/d)');
title('Per-Well Water: code (—) vs IAM (– –)'); legend('Location','best'); axis tight;

% Plot 3: Per-well BHP (code solid vs IAM dashed)
subplot(3, 4, 3); hold on; grid on;
for iw = 1:n_wells
    plot(time_vec, history.BHP(:,iw), '-', 'LineWidth', 2, ...
        'Color', colors(iw,:), 'DisplayName', names{iw});
end
if have_iam
    for iw = 1:n_iam
        plot(iam_dates, IAMcmp.BHP(:,iw), '--', 'LineWidth', 1.3, ...
            'Color', colors(iw,:), 'HandleVisibility','off');
    end
end
xlabel('Date'); ylabel('BHP (bar)');
title('Per-Well BHP: code (—) vs IAM (– –)'); legend('Location','best'); axis tight;

% Plot 4: Per-well THP (code solid vs IAM dashed)
subplot(3, 4, 4); hold on; grid on;
for iw = 1:n_wells
    plot(time_vec, history.THP(:,iw), '-', 'LineWidth', 2, ...
        'Color', colors(iw,:), 'DisplayName', names{iw});
end
if have_iam
    for iw = 1:n_iam
        plot(iam_dates, IAMcmp.THP(:,iw), '--', 'LineWidth', 1.3, ...
            'Color', colors(iw,:), 'HandleVisibility','off');
    end
end
xlabel('Date'); ylabel('THP (bar)');
title('Per-Well THP: code (—) vs IAM (– –)'); legend('Location','best'); axis tight;

% Plot 5: Total Gas Production (code + IAM field overlay)
subplot(3, 4, 5); hold on; grid on;
plot(time_vec, sum(history.Q_gas,2)/1e6, 'b-', 'LineWidth', 2, 'DisplayName', 'code');
if have_iam
    plot(iam_dates, sum(IAMcmp.Gas,2)/1e6, 'k--', 'LineWidth', 1.3, 'DisplayName', 'IAM');
    legend('Location','best');
end
xlabel('Date'); ylabel('Rate (MMscm/d)');
title('Total Gas Production'); axis tight;

% Plot 6: Manifold pressure (code)
subplot(3, 4, 6); hold on; grid on;
plot(time_vec, history.manifold_P, 'm-', 'LineWidth', 2);
xlabel('Date'); ylabel('Pressure (bar)');
title('Manifold Pressure'); axis tight;

% Plot 7: Remaining Gas In Place (code)
subplot(3, 4, 7); hold on; grid on;
plot(time_vec, history.RGIP/1e9, 'b-', 'LineWidth', 2);
yline(igip/1e9, 'r--', 'IGIP');
xlabel('Date'); ylabel('Gas In Place (Gscm)');
title('Remaining Gas In Place'); axis tight;

% Plot 8: Recovery factor (code)
subplot(3, 4, 8); hold on; grid on;
plot(time_vec, recovery, 'k-', 'LineWidth', 2);
xlabel('Date'); ylabel('Recovery (%)');
title('Recovery Factor'); axis tight;

% Plot 9: Network Pressure Evolution (code)
subplot(3, 4, 9); hold on; grid on;
plot(time_vec, mean(history.BHP,2), 'b-', 'LineWidth', 2, 'DisplayName', 'BHP avg');
plot(time_vec, mean(history.THP,2), 'r-', 'LineWidth', 2, 'DisplayName', 'THP avg');
plot(time_vec, history.manifold_P, 'm-', 'LineWidth', 2, 'DisplayName', 'Manifold');
plot(time_vec, history.sink_P, 'c-', 'LineWidth', 2, 'DisplayName', 'Sink');
xlabel('Date'); ylabel('Pressure (bar)');
title('Network Pressure Evolution'); legend('Location', 'best'); axis tight;

% Plot 10: Field Water-Gas Ratio (code)
subplot(3, 4, 10); hold on; grid on;
plot(time_vec, history.WGR_field, '-', 'LineWidth', 2, 'Color', [0 0.45 0.74]);
xlabel('Date'); ylabel('WGR (m^3 water / 10^6 m^3 gas)');
title('Field Water-Gas Ratio'); axis tight;

% Plot 11: Sink pressure + user floor (code)
subplot(3, 4, 11); hold on; grid on;
plot(time_vec, history.sink_P, 'c-', 'LineWidth', 2, 'DisplayName', 'Sink');
plot(time_vec, history.sink_P_floor, 'r--', 'LineWidth', 1.2, 'DisplayName', 'User floor');
xlabel('Date'); ylabel('Pressure (bar)');
title('Sink Pressure (cyan) & user floor (red)'); legend('Location','best'); axis tight;

% Plot 12: Iterations per step (code)
subplot(3, 4, 12); hold on; grid on;
plot(time_vec, history.iterations, 'bo-', 'LineWidth', 1);
xlabel('Date'); ylabel('Iterations');
title('Convergence Iterations'); axis tight;

sgtitle(sprintf('FINAL SUMMARY - %s%s', strrep(case_tag, '_', ' '), ...
    ternary_str(have_iam, '  (code — vs IAM – –)', '')), 'FontWeight', 'bold');
end   % final_plots

%% EXPORT TO EXCEL (Field, Trunkline and Summary sheets)
Dtag = strrep(sprintf('%g', D_trunk), '.', 'p');
filename = sprintf('mrst_coupled_results_%s.xlsx', case_tag);
if write_excel
time_d   = history.time_days(:);
date_col = time_vec(:);
vn = @(suffix) [{'Time_days'}, strcat(wellNames, suffix)];
bhp_table     = array2table([time_d, history.BHP],     'VariableNames', vn('_bar'));
thp_table     = array2table([time_d, history.THP],     'VariableNames', vn('_bar'));
qgas_table    = array2table([time_d, history.Q_gas],   'VariableNames', vn('_scmD'));
qwater_table  = array2table([time_d, history.Q_water], 'VariableNames', vn('_m3d'));
network_table = array2table([time_d, history.manifold_P', history.sink_P', history.sink_P_floor', history.avg_res_pressure', history.rate_scaling'], ...
    'VariableNames', {'Time_days', 'Manifold_P_bar', 'Sink_P_bar', 'Sink_P_floor_bar', 'Avg_Res_P_bar', 'Rate_Fraction'});
rgip_table    = array2table([time_d, history.RGIP', recovery'], ...
    'VariableNames', {'Time_days', 'RGIP_scm', 'Recovery_pct'});
wgr_table     = array2table([time_d, history.WGR_field'], ...
    'VariableNames', {'Time_days', 'WGR_m3water_per_1e6m3gas'});
field_table   = array2table([time_d, history.plateau', sum(history.Q_gas,2), sum(history.Q_water,2), ...
                             cum_gas, cum_wat, RF_cum, history.WGR_field', history.avg_res_pressure', ...
                             history.manifold_P', history.sink_P'], ...
    'VariableNames', {'Time_days', 'Plateau', 'Gas_rate_sm3d', 'Water_rate_sm3d', 'Cum_gas_sm3', ...
                      'Cum_water_sm3', 'RF_pct', 'WGR_m3_per_1e6sm3', 'Avg_Res_P_bar', 'Manifold_P_bar', 'Sink_P_bar'});
trunk_table   = array2table([time_d, history.plateau', sum(history.Q_gas,2)/1e6, sum(history.Q_water,2), ...
                             history.manifold_P', history.sink_P', TL_inv, TL_hlmax, TL_vratio], ...
    'VariableNames', {'Time_days', 'Plateau', 'Gas_rate_MMscm_d', 'Water_rate_m3d', 'Inlet_P_manifold_bar', ...
                      'Outlet_P_sink_bar', 'Liquid_inventory_m3', 'Max_holdup', 'Max_v_over_ve_noslip'});

% Calendar date in front of every sheet (matches the IAM export).
bhp_table     = addvars(bhp_table,     date_col, 'Before', 1, 'NewVariableNames', 'Date');
thp_table     = addvars(thp_table,     date_col, 'Before', 1, 'NewVariableNames', 'Date');
qgas_table    = addvars(qgas_table,    date_col, 'Before', 1, 'NewVariableNames', 'Date');
qwater_table  = addvars(qwater_table,  date_col, 'Before', 1, 'NewVariableNames', 'Date');
network_table = addvars(network_table, date_col, 'Before', 1, 'NewVariableNames', 'Date');
rgip_table    = addvars(rgip_table,    date_col, 'Before', 1, 'NewVariableNames', 'Date');
wgr_table     = addvars(wgr_table,     date_col, 'Before', 1, 'NewVariableNames', 'Date');
field_table   = addvars(field_table,   date_col, 'Before', 1, 'NewVariableNames', 'Date');
trunk_table   = addvars(trunk_table,   date_col, 'Before', 1, 'NewVariableNames', 'Date');

try, mrst_ver = mrstVersion(); catch, mrst_ver = 'see MRST folder'; end
if isnumeric(mrst_ver), mrst_ver = num2str(mrst_ver); end
summary_cells = {
    'Code', 'MRST_Coupled_Network.m';
    'Case', case_tag;
    'MATLAB / MRST version', sprintf('%s / %s', version, char(string(mrst_ver)));
    'Start date; steps', sprintf('%d-01-01; %d (%s)', startYear_input, n_timesteps, stepMode);
    'Trunkline ID (in); sink pressure (bar)', sprintf('%g; %g', D_trunk, sink_P_floor);
    'Field plateau rate (MMscm/d); wells', sprintf('%g; %d (%s)', Qfield_input, n_wells, strjoin(wellNames, ', '));
    'Porosity; permeability (mD); initial Sg', sprintf('%g; %g; %g', poro_input, perm_input, Sg0_input);
    'Water PVT; well control (plateau)', sprintf('%s; %s', waterPVT, rateType);
    'Lift table', vfp_file;
    'Beggs & Brill C limit; hold-up variant', sprintf('%g; %d', P1_C_CAP, P1_BB_VARIANT);
    'IGIP (sm3)', igip;
    'Plateau ends (last step at >= 99.5% of target)', plateau_end_txt;
    'Plateau length (years)', plateau_yrs;
    'Cumulative gas at the end (sm3)', cum_gas(end);
    'Recovery factor at the end (% of IGIP)', RF_cum(end);
    'Cumulative water at the end (sm3)', cum_wat(end);
    'Decline steps', sum(history.plateau == 0);
    'Decline steps choked back to the rate limits', n_choked;
    'Manifold-pressure fallback steps (dead/infeasible/choked/unsettled)', sprintf('%d (%d/%d/%d/%d)', n_net_fb, n_fb_reason);
    'Decline check: largest |well arrival - manifold| (bar)', arrival_dev_max;
    'Decline steps with |arrival - manifold| > max(5 bar, 3%)', n_decl_offbal;
    'Max velocity / erosional velocity, no-slip (-)', vr_max;
    'Max liquid inventory in the trunkline (m3)', inv_max;
    'Shut-in rule', sprintf('decline well shut in when it cannot flow against the network or its gas rate < %.2f MMscm/d', q_min_well);
    'Wells shut in (date, reason)', shut_list_txt;
    'Field abandoned (every well shut in)', abandon_txt;
    'Run time (s)', run_time_s;
    'of which live figure (s)', plot_time_s;
    'Simulation time without the live figure (s)', run_time_s - plot_time_s};

if exist(filename, 'file'), delete(filename); end   % avoid stale-sheet mixing
writetable(field_table, filename, 'Sheet', 'Field');
writetable(bhp_table, filename, 'Sheet', 'BHP');
writetable(thp_table, filename, 'Sheet', 'THP');
writetable(qgas_table, filename, 'Sheet', 'QGas_scmD');
writetable(qwater_table, filename, 'Sheet', 'QWater');
writetable(network_table, filename, 'Sheet', 'Network');
writetable(trunk_table, filename, 'Sheet', 'Trunkline');
writetable(rgip_table, filename, 'Sheet', 'RGIP');
writetable(wgr_table, filename, 'Sheet', 'WGR_field');
writecell(summary_cells, filename, 'Sheet', 'Summary');

% Embed one line chart per sheet, plotting every non-Date/non-Time_days
% column vs the Date column. Windows only (uses Excel COM automation); on
% other OSes the workbook still contains the tables, just no embedded charts.
sheet_titles = {
    'BHP',        sprintf('BHP vs Date (D=%g in)', D_trunk),        'BHP (bar)';
    'THP',        sprintf('THP vs Date (D=%g in)', D_trunk),        'THP (bar)';
    'QGas_scmD',  sprintf('Gas rate vs Date (D=%g in)', D_trunk),   'Gas rate (scm/d)';
    'QWater',     sprintf('Water rate vs Date (D=%g in)', D_trunk), 'Water rate (m^3/d)';
    'Network',    sprintf('Network pressures vs Date (D=%g in)', D_trunk), 'Pressure (bar) / fraction';
    'RGIP',       sprintf('RGIP & recovery vs Date (D=%g in)', D_trunk),  'RGIP (scm) / Recovery (%)';
    'WGR_field',  sprintf('Field WGR vs Date (D=%g in)', D_trunk),  'WGR (m^3/10^6 m^3)'};
try
    embed_charts_vs_date(filename, sheet_titles);
catch ME
    fprintf('  [note] embedded charts skipped: %s\n', ME.message);
end

% Trunkline profile workbooks (hold-up and velocity)
if ~isempty(TPc)
    hu_file = strrep(filename, '.xlsx', '_trunk_holdup.xlsx');
    ve_file = strrep(filename, '.xlsx', '_trunk_velocity.xlsx');
    try
        write_trunk_profiles(TPc, hu_file, ve_file, D_trunk);
        fprintf('Trunkline profiles saved to: %s, %s\n', hu_file, ve_file);
    catch ME
        fprintf('  [note] trunkline profile workbooks skipped: %s\n', ME.message);
    end
end
end   % write_excel

fprintf('Results saved to: %s\n\n', filename);

% ---- store this case for the all-cases summary ----
SENS(iD).D            = D_trunk;
SENS(iD).sink         = sink_P_floor;
SENS(iD).Q            = Qfield_input;
SENS(iD).nW           = n_wells;
SENS(iD).poro         = poro_input;
SENS(iD).igip_Gscm    = igip/1e9;
SENS(iD).dates        = time_vec(:);
SENS(iD).Qfield       = sum(history.Q_gas, 2)/1e6;
SENS(iD).Qwater       = sum(history.Q_water, 2);
SENS(iD).manifold     = history.manifold_P(:);
SENS(iD).plateau_yrs  = plateau_yrs;
SENS(iD).plateau_end  = plateau_end_txt;
SENS(iD).cum_Gscm     = cum_gas(end)/1e9;
SENS(iD).recovery_end = RF_cum(end);
SENS(iD).cum_water_m3 = cum_wat(end);
SENS(iD).final_rate   = sum(history.Q_gas(end,:))/1e6;
SENS(iD).vr_max       = vr_max;
SENS(iD).inv_max      = inv_max;
SENS(iD).n_fallback   = n_net_fb;
SENS(iD).check_max    = arrival_dev_max;
SENS(iD).run_time_s   = run_time_s;
SENS(iD).n_shut       = sum(well_shut);
SENS(iD).abandon      = abandon_txt;
SENS(iD).sim_time_s   = run_time_s - plot_time_s;
SENS(iD).xlsx         = filename;
SENS(iD).ok           = true;

catch ME_case
    fprintf('\n*** CASE %s FAILED: %s\n', case_tag, ME_case.message);
    try, fprintf('%s\n', getReport(ME_case, 'extended', 'hyperlinks', 'off')); catch, end
    SENS(iD).ok = false;  SENS(iD).error = ME_case.message;
end
fprintf('Case %d / %d finished; batch time so far %.1f min\n', iD, n_sens, toc(t_batch)/60);
end   % <-- case loop

%% =====================================================================
%% ALL-CASES SUMMARY (console, workbook and one figure)
%% =====================================================================
ok_c = find([SENS.ok]);
fprintf('\nAll cases finished in %.1f min: %d of %d ok.\n', toc(t_batch)/60, numel(ok_c), n_sens);
for k = find(~[SENS.ok])
    fprintf('  FAILED: %s\n', SENS(k).tag);
end
if ~isempty(ok_c)
    nk = numel(ok_c);
    C = cell(nk+1, 20);
    C(1,:) = {'Case', 'Trunkline_in', 'Sink_bar', 'Field_rate_MMscm_d', 'Wells', 'Porosity', 'IGIP_Gscm', ...
              'Plateau_years', 'Plateau_end', 'CumGas_Gscm', 'RF_pct', 'CumWater_m3', 'Final_rate_MMscm_d', ...
              'Max_v_over_ve_noslip', 'Max_liquid_inventory_m3', 'Fallback_steps', 'Check_max_bar', 'Run_time_s', ...
              'Wells_shut_in', 'Abandoned'};
    for j = 1:nk
        S = SENS(ok_c(j));
        C(j+1,:) = {S.tag, S.D, S.sink, S.Q, S.nW, S.poro, S.igip_Gscm, S.plateau_yrs, S.plateau_end, ...
                    S.cum_Gscm, S.recovery_end, S.cum_water_m3, S.final_rate, S.vr_max, S.inv_max, ...
                    S.n_fallback, S.check_max, S.run_time_s, S.n_shut, S.abandon};
        fprintf('  %-40s plateau %5.2f yr | cum gas %6.2f Gscm (RF %5.2f%%) | max v/ve %.2f | inventory %5.0f m3 | abandoned %s | %6.0f s\n', ...
            S.tag, S.plateau_yrs, S.cum_Gscm, S.recovery_end, S.vr_max, S.inv_max, S.abandon, S.run_time_s);
    end
    % time series of all cases side by side (same time steps; a shorter run is padded with NaN)
    nT_c = arrayfun(@(x) numel(x.Qfield), SENS(ok_c));
    [~, jl] = max(nT_c);
    dates_all = SENS(ok_c(jl)).dates;
    Mg = NaN(numel(dates_all), nk);  Mw = Mg;  Mm = Mg;
    for j = 1:nk
        S = SENS(ok_c(j));  n = numel(S.Qfield);
        Mg(1:n,j) = S.Qfield;  Mw(1:n,j) = S.Qwater;  Mm(1:n,j) = S.manifold;
    end
    if write_excel
        all_file = 'mrst_coupled_results_all_cases.xlsx';
        if exist(all_file, 'file'), delete(all_file); end
        writecell(C, all_file, 'Sheet', 'Summary');
        vn_c = matlab.lang.makeUniqueStrings(matlab.lang.makeValidName({SENS(ok_c).name}));
        Tg = [table(dates_all, 'VariableNames', {'Date'}), array2table(Mg, 'VariableNames', vn_c)];
        Tw = [table(dates_all, 'VariableNames', {'Date'}), array2table(Mw, 'VariableNames', vn_c)];
        Tm = [table(dates_all, 'VariableNames', {'Date'}), array2table(Mm, 'VariableNames', vn_c)];
        writetable(Tg, all_file, 'Sheet', 'Field_gas_MMscm_d');
        writetable(Tw, all_file, 'Sheet', 'Field_water_m3_d');
        writetable(Tm, all_file, 'Sheet', 'Manifold_P_bar');
        fprintf('All-cases summary saved to: %s\n', all_file);
    end
    if final_plots
        figure('Name', 'All cases', 'NumberTitle', 'off', 'Position', [80 80 1500 450]);
        ttl = {'Field gas rate (MMscm/d)', 'Field water rate (m^3/d)', 'Manifold pressure (bar)'};
        M3 = {Mg, Mw, Mm};
        for sp = 1:3
            subplot(1,3,sp); hold on; grid on;
            for j = 1:nk
                plot(dates_all, M3{sp}(:,j), 'LineWidth', 1.8, 'DisplayName', strrep(SENS(ok_c(j)).name, '_', ' '));
            end
            xlabel('Date'); ylabel(ttl{sp}); title(ttl{sp});
            if sp == 1, legend('Location', 'best'); end
        end
    end
end


%% ========================================================================
%% NETWORK FUNCTIONS: lift table, flowlines, trunkline and pipe-flow physics
%% (revised Beggs & Brill with the Payne factor, Peng-Robinson methane,
%% Lee-Gonzalez-Eakin gas viscosity, Moody friction)
%% ========================================================================

% ---- Load an ECLIPSE VFPPROD table (FIELD units) from file ----------
% Returns a struct with axes (gas[MSCF/d], thp[psia], wgr[STB/MSCF]) and the
% BHP body array sized [nTHP x nWGR x nGAS] in psia. Maps (gas,thp,wgr)->BHP.
function VFP = load_vfp(fname)
    raw = fileread(fname);

    grab = @(hdr) sscanf_after(raw, hdr);
    VFP.gas = grab('-- GAS flowrate values, units are MSCF/DAY');   % MSCF/day
    VFP.thp = grab('-- THP values, units are PSIA');                % psia
    VFP.wgr = grab('-- WGR  values, units are STB/MSCF');           % STB/MSCF

    nG = numel(VFP.gas);  nT = numel(VFP.thp);  nW = numel(VFP.wgr);
    VFP.BHP = zeros(nT, nW, nG);   % [thp, wgr, gas] -> psia

    % Body: records "ti wi oi ai  v1 v2 ... vnG /"
    bodyStart = strfind(raw, '-- Table body: BHP values, units are PSIA');
    body = raw(bodyStart(1):end);
    % Drop the header LINE itself (everything up to and incl. its newline),
    % otherwise the comment text "-- Table body..." would contaminate the
    % first record when we split on '/'.
    nl = find(body == newline, 1, 'first');
    if ~isempty(nl), body = body(nl+1:end); end
    recs = strsplit(body, '/');
    for k = 1:numel(recs)
        t = sscanf(recs{k}, '%f');
        if numel(t) < 4 + nG, continue; end
        ti = t(1); wi = t(2);
        vals = t(5:4+nG);
        if numel(vals) == nG && ti>=1 && ti<=nT && wi>=1 && wi<=nW
            VFP.BHP(ti, wi, :) = reshape(vals, 1, 1, nG);
        end
    end
end

% helper: read the numeric list that appears right after a header, up to '/'
function v = sscanf_after(raw, hdr)
    i = strfind(raw, hdr);
    chunk = raw(i(1)+numel(hdr):end);
    slash = strfind(chunk, '/');
    chunk = chunk(1:slash(1)-1);
    v = sscanf(chunk, '%f');
end

% ---- THP from BHP via the VFP table -------------------------------------
%   BHP_bar  : bottomhole pressure [bar]
%   Qg_m3d   : gas rate [m3/day, std]
%   WGR_bbl  : water-gas ratio [bbl/MMSCF]  (simulator convention)
% Interpolates BHP(thp) at the given (gas,wgr), then inverts for THP.
function THP_bar = calc_THP_from_BHP_vfp(BHP_bar, Qg_m3d, WGR_bbl, VFP)
    if Qg_m3d < 1
        THP_bar = max(1, BHP_bar - 1);  return;
    end
    % unit conversions to FIELD/table units
    psia_per_bar = 14.5037738;
    BHP_psia = BHP_bar * psia_per_bar;
    % Gas rate -> VFP gas axis in MSCF/d: Qg[sm3/d] / 28.3168 (plain unit
    % conversion, 28.3168 sm3 per MSCF).
    Qg_mscfd = Qg_m3d / VFP.gas_div;
    % WGR -> table axis: bbl/MMSCF -> STB/MSCF is /1000.
    WGR_stb  = WGR_bbl / 1000;                  % bbl/MMSCF -> table STB/MSCF

    % clamp query point into table range (axes are ascending)
    g = min(max(Qg_mscfd, VFP.gas(1)), VFP.gas(end));
    w = min(max(WGR_stb,  VFP.wgr(1)), VFP.wgr(end));

    % BHP as a function of THP at this (w,g): interpolate each THP node in
    % the (wgr,gas) plane, giving a 1-D BHP(thp) curve, then invert.
    nT = numel(VFP.thp);
    bcurve = zeros(nT,1);
    for it = 1:nT
        slab = squeeze(VFP.BHP(it, :, :));      % [nWGR x nGAS] psia
        bcurve(it) = interp2_clamped(VFP.wgr, VFP.gas, slab, w, g);
    end

    thp = VFP.thp(:);
    % One-time warning when the queried BHP falls outside the band the
    % table can represent at this (rate, WGR) - e.g. very low BHP late in
    % life. The lookup then clamps to the table edge; sustained operation
    % there needs a WIDER VFP table.
    persistent warned_bhp_edge
    if isempty(warned_bhp_edge), warned_bhp_edge = false; end
    if ~warned_bhp_edge && (BHP_psia <= bcurve(1) || BHP_psia >= bcurve(end))
        warned_bhp_edge = true;
        fprintf(['[VFP WARNING] BHP %.1f bar is outside the representable band ' ...
                 '[%.1f, %.1f] bar at this rate/WGR; THP clamped to a table edge.\n'], ...
                BHP_bar, bcurve(1)/psia_per_bar, bcurve(end)/psia_per_bar);
    end
    % BHP increases with THP -> monotone invert
    if BHP_psia <= bcurve(1)
        THP_psia = thp(1);
    elseif BHP_psia >= bcurve(end)
        THP_psia = thp(end);
    else
        THP_psia = interp1(bcurve, thp, BHP_psia, 'linear');
    end
    THP_bar = THP_psia / psia_per_bar;
end

% bilinear interpolation of V[x,y] (x along dim1, y along dim2) at (xi,yi),
% with clamping to the grid edges. x and y are ascending vectors.
function vi = interp2_clamped(x, y, V, xi, yi)
    x = x(:);  y = y(:);
    xi = min(max(xi, x(1)), x(end));
    yi = min(max(yi, y(1)), y(end));
    ix = find(x <= xi, 1, 'last');  if ix >= numel(x), ix = numel(x)-1; end
    iy = find(y <= yi, 1, 'last');  if iy >= numel(y), iy = numel(y)-1; end
    tx = (xi - x(ix)) / (x(ix+1) - x(ix));
    ty = (yi - y(iy)) / (y(iy+1) - y(iy));
    v00 = V(ix,   iy);    v10 = V(ix+1, iy);
    v01 = V(ix,   iy+1);  v11 = V(ix+1, iy+1);
    vi = (1-tx)*(1-ty)*v00 + tx*(1-ty)*v10 + (1-tx)*ty*v01 + tx*ty*v11;
end

% ---- FORWARD VFP lookup: BHP from (THP, gas, WGR) ------------------------
% Direct trilinear interpolation of the table (the exact inverse of
% calc_THP_from_BHP_vfp).
function BHP_bar = calc_BHP_from_THP_vfp(THP_bar, Qg_m3d, WGR_bbl, VFP)
    if Qg_m3d < 1
        BHP_bar = THP_bar + 1;  return;
    end
    psia_per_bar = 14.5037738;
    g = Qg_m3d / VFP.gas_div;             % same gas-axis convention as the inverse
    w = WGR_bbl / 1000;                   % plain true-SCF base
    g = min(max(g, VFP.gas(1)), VFP.gas(end));
    w = min(max(w, VFP.wgr(1)), VFP.wgr(end));
    nT = numel(VFP.thp);
    t = THP_bar * psia_per_bar;
    t = min(max(t, VFP.thp(1)), VFP.thp(end));
    it = find(VFP.thp <= t, 1, 'last');  if it >= nT, it = nT-1; end
    tt = (t - VFP.thp(it)) / (VFP.thp(it+1) - VFP.thp(it));
    b0 = interp2_clamped(VFP.wgr, VFP.gas, squeeze(VFP.BHP(it,  :,:)), w, g);
    b1 = interp2_clamped(VFP.wgr, VFP.gas, squeeze(VFP.BHP(it+1,:,:)), w, g);
    BHP_bar = ((1-tt)*b0 + tt*b1) / psia_per_bar;
end

% ---- Lowest manifold pressure the trunkline allows at this sink pressure
% (the minimum over field rates: friction raises it at high rates, liquid
% hold-up in the uphill section raises it again at low rates). Coarse search,
% used only before a field is declared abandoned.
function Pm_min = min_manifold_pressure(sink_bar, WGR, D_trunk)
    Pm_min = Inf;
    for q = [0.1 0.25 0.5 0.75 1 1.5 2 3 4 6]
        Pm = calc_manifold_from_sink(sink_bar, q, WGR, D_trunk);
        if ~isnan(Pm), Pm_min = min(Pm_min, Pm); end
    end
    if ~isfinite(Pm_min), Pm_min = sink_bar; end
end

% ---- WGR in bbl/MMSCF from gas rate (m3/d) and water/gas ratio
function wgr = wgr_bbl(Qg_m3d, qw_per_qg)
    if Qg_m3d <= 1
        wgr = 0; return;
    end
    Qw_m3d = qw_per_qg * Qg_m3d;
    wgr = min((Qw_m3d * 6.29) / (Qg_m3d / 28317), 100);   % bbl/MMSCF
end

% ---- Total deliverable gas rate at a trial manifold pressure ----------
% For the given common manifold pressure P_man, each well's rate is solved so
% its string (reservoir PI + wellbore + 12" flowline) lands exactly on P_man,
% capped at well_cap. Returns total (scm/d), the per-well rates, and the
% per-well BHP targets that achieve them.
function [Qtot, Qg_each, BHP_each] = deal_total_rate(P_man, PI_w, Pres_w, ...
                                          Qw_per_Qg, Lflow_m, well_cap, n_wells, VFP)
    Qg_each  = zeros(n_wells,1);
    BHP_each = zeros(n_wells,1);
    for iw = 1:n_wells
        [Qg_each(iw), BHP_each(iw)] = well_rate_at_manifold( ...
            P_man, PI_w(iw), Pres_w(iw), Qw_per_Qg(iw), Lflow_m(iw), well_cap, VFP);
    end
    Qtot = sum(Qg_each);
end

% ---- single well's deliverable rate against a manifold pressure -----------
% Solve for BHP such that flowline(VFP(BHP,Q),Q,L) = P_man, with
% Q = PI*(Pres-BHP) (UNcapped during the solve). arrival_pressure(BHP) is
% monotic increasing in BHP (higher BHP -> less Q -> smaller drops -> higher
% arrival), so bisection on BHP is robust. The per-well cap is applied AFTER
% the solve as a constraint: if the unconstrained rate exceeds well_cap, the
% well is cap-limited and we set Q=well_cap with the consistent BHP.
function [Qg, BHP] = well_rate_at_manifold(P_man, PI, Pres, qw_per_qg, L_m, well_cap, VFP)
    if PI <= 0 || Pres <= P_man
        Qg = 0; BHP = Pres; return;
    end
    BHP_lo = max(P_man*0.2, 20);
    BHP_hi = Pres;
    Pm_of = @(bhp) arrival_pressure(bhp, PI, Pres, qw_per_qg, L_m, well_cap, VFP);

    Pm_lo = Pm_of(BHP_lo);   % low BHP -> high Q -> low arrival
    Pm_hi = Pm_of(BHP_hi);   % BHP=Pres -> Q=0 -> arrival high (~Pres)

    if Pm_hi <= P_man
        % even zero flow can't reach P_man (shouldn't happen) -> no flow
        Qg = 0; BHP = Pres; return;
    end
    if Pm_lo >= P_man
        % even at max drawdown the arrival is above P_man: the well can only
        % flow a small amount; the bisection below still resolves it, but guard
        % the bracket so BHP_lo is a valid high-rate end.
        BHP = BHP_lo;
    else
        % Bisection on BHP so arrival == P_man (monotone, no flat region now)
        for it = 1:80
            BHP = 0.5*(BHP_lo + BHP_hi);
            Pm  = Pm_of(BHP);
            if Pm < P_man
                BHP_lo = BHP;   % arrival too low -> raise BHP (less flow)
            else
                BHP_hi = BHP;
            end
            if abs(Pm - P_man) < 0.02, break; end
        end
    end

    Qg = max(PI*(Pres-BHP), 0);          % unconstrained reservoir rate
    if Qg > well_cap
        % cap-limited: pin to cap and back out the consistent (higher) BHP
        Qg  = well_cap;
        BHP = Pres - well_cap/PI;
    end
end

% ---- Flowline arrival pressure for a well at a given BHP -------
% Uses the VFP table for BHP->THP (instead of the wellbore marcher).
% NOTE: the per-well rate cap is NOT applied here. Clamping Qg to well_cap
% inside this hydraulic relation would make arrival_pressure(BHP) FLAT for all
% BHP below the cap threshold, destroying the monotonicity the BHP bisection
% relies on and causing discrete rate "steps". The cap is a constraint applied
% only when the final well rate is reported (in well_rate_at_manifold).
function Pm = arrival_pressure(BHP, PI, Pres, qw_per_qg, L_m, well_cap, VFP) %#ok<INUSD>
    Qg = max(PI*(Pres-BHP), 0);                         % scm/d (UNcapped)
    if Qg < 1
        Pm = BHP;   % negligible flow: no drops
        return;
    end
    wgr = wgr_bbl(Qg, qw_per_qg);
    thp = calc_THP_from_BHP_vfp(BHP, Qg, wgr, VFP);     % VFP lookup
    if isnan(thp), Pm = 1; return; end
    pm = flowline_THP_to_manifold(thp, Qg/1e6, wgr, L_m);
    if isnan(pm), Pm = 1; else, Pm = pm; end
end

% ---- Embed one line chart per sheet, plotting every non-Date/non-
% Time_days column vs the Date column. Uses Excel COM automation (Windows
% only). Skipped gracefully elsewhere. sheet_titles is Nx3 cellstr:
%   {sheet_name, chart_title, y_axis_label}
function embed_charts_vs_date(xlsx_file, sheet_titles)
    if ~ispc
        error('embedded charts require Windows/Excel (ispc==false)');
    end
    xlPath = char(java.io.File(xlsx_file).getAbsolutePath());
    xl = actxserver('Excel.Application');
    cleanupObj = onCleanup(@() cleanup_excel(xl));
    xl.Visible = false;
    xl.DisplayAlerts = false;
    wb = xl.Workbooks.Open(xlPath);

    xlLine = 4; xlColumns = 2; xlCategoryScale = 1;
    for k = 1:size(sheet_titles,1)
        sname = sheet_titles{k,1};
        try
            sh = wb.Sheets.Item(sname);
        catch
            continue;   % sheet missing -> skip
        end
        used   = sh.UsedRange;
        nRows  = used.Rows.Count;
        nCols  = used.Columns.Count;
        if nRows < 3 || nCols < 2, continue; end

        % Headers on row 1; Date in col 1, numeric data cols 2..nCols.
        % Chart placement: two columns to the right of the data, sized so
        % it doesn't cover the numbers.
        anchor = sh.Cells.Item(1, nCols + 2);
        left   = anchor.Left;  top = anchor.Top;
        chObj  = sh.ChartObjects.Add(left, top, 640, 340);
        ch     = chObj.Chart;
        ch.ChartType = xlLine;

        data_range = sh.Range(sh.Cells.Item(1,1), sh.Cells.Item(nRows, nCols));
        ch.SetSourceData(data_range, xlColumns);
        try
            ch.PlotBy = xlColumns;
        catch, end
        try
            ch.Axes(1).CategoryType = xlCategoryScale;   % category (dates)
        catch, end

        ch.HasTitle = true;
        ch.ChartTitle.Text = sheet_titles{k,2};
        try
            ch.Axes(1).HasTitle = true;
            ch.Axes(1).AxisTitle.Text = 'Date';
            ch.Axes(2).HasTitle = true;
            ch.Axes(2).AxisTitle.Text = sheet_titles{k,3};
        catch, end

        % If a "Time_days" series exists (it's always column 2 when Date is
        % column 1 in the tables built above), hide it - Date is preferred.
        try
            for s = 1:ch.SeriesCollection.Count
                snm = ch.SeriesCollection.Item(s).Name;
                if ~isempty(strfind(lower(char(snm)), 'time_days'))
                    ch.SeriesCollection.Item(s).Format.Line.Visible = 0;
                    ch.SeriesCollection.Item(s).MarkerStyle = -4142; % xlMarkerStyleNone
                end
            end
        catch, end
    end

    wb.Save();
    wb.Close(false);
end

function cleanup_excel(xl)
    try, xl.Quit(); end %#ok<TRYNC>
    try, delete(xl); end %#ok<TRYNC>
end

% ---- Load one INTERSECT-PIPESIM (IAM) case (matched by diameter and, when available, sink) ---
% Auto-detects the file layout:
%  * WIDE  (Plotting_0005.xlsx style) - single sheet, header on row 3 with
%    "<CASE>, <ID>, <PROPERTY>" per column. Supports both diameter and sink
%    sensitivity cases; matched by BOTH D_target and sink_target.
%  * BLOCK (older export layout) - diameters stacked vertically
%    with title rows like "..._<D>_INCHES_...". Diameter-only match; sink is
%    silently ignored.
% Returns struct with .ok, .t_days, .BHP/.Gas/.THP/.Water (n x 4 for wells
% B,C,D,E), and .matched_case (a short label describing what was picked), or
% .ok=false when nothing suitable is found in the file.
function IAM = load_iam_block(iam_file, D_target, sink_target, start_dt)
    IAM = struct('ok', false, 't_days', [], 'BHP', [], 'Gas', [], ...
                 'THP', [], 'Water', [], 'matched_case', '');
    if exist(iam_file, 'file') ~= 2, return; end
    try
        [~, ~, raw] = xlsread(iam_file);
    catch
        try, raw = readcell(iam_file); catch, return; end
    end
    if size(raw,1) < 5 || size(raw,2) < 2, return; end

    % --- format probe: WIDE if row 3 col 2 is a "<case>, <id>, <prop>" label
    hdr3 = raw{3,2};
    is_wide = (ischar(hdr3) || isstring(hdr3)) && ...
              (numel(strsplit(char(hdr3), ',')) == 3);
    if is_wide
        IAM = load_iam_wide(raw, D_target, sink_target, start_dt);
    else
        IAM = load_iam_block_stacked(raw, D_target, start_dt);
    end
end

% -- WIDE parser: single sheet, row 3 = <case>, <ident>, <property> --------
function IAM = load_iam_wide(raw, D_target, sink_target, start_dt)
    IAM = struct('ok', false, 't_days', [], 'BHP', [], 'Gas', [], ...
                 'THP', [], 'Water', [], 'matched_case', '');
    nR = size(raw,1); nC = size(raw,2);
    labels = raw(3, :);
    % Build case -> (per-well property -> column)
    CASES = struct();
    cKeys = {};
    for j = 2:nC
        lab = labels{j};
        if ~(ischar(lab) || isstring(lab)), continue; end
        parts = strsplit(char(lab), ',');
        if numel(parts) ~= 3, continue; end
        casename = strtrim(parts{1});
        ident    = strtrim(parts{2});
        prop     = strtrim(parts{3});
        pkey = property_key(prop);
        if isempty(pkey), continue; end
        ckey = matlab.lang.makeValidName(casename);
        if ~isfield(CASES, ckey)
            CASES.(ckey).name = casename;  CASES.(ckey).cols = struct();
            cKeys{end+1} = ckey; %#ok<AGROW>
        end
        ikey = matlab.lang.makeValidName(ident);
        if ~isfield(CASES.(ckey).cols, ikey)
            CASES.(ckey).cols.(ikey) = struct();
        end
        CASES.(ckey).cols.(ikey).(pkey) = j;
    end
    if isempty(cKeys), return; end

    % --- pick the best case name for this run: diameter first, sink second
    best = ''; best_score = -inf;
    for k = 1:numel(cKeys)
        nm = CASES.(cKeys{k}).name; U = upper(nm);
        % diameter must match
        dOK = contains(U, sprintf('_%g_INCH', D_target)) || ...
              contains(U, sprintf('_%d_INCH', round(D_target)));
        if ~dOK, continue; end
        % sink match: prefer "SINK<N>" tag when the user's sink is non-default;
        % otherwise prefer names WITHOUT any SINK tag (base case).
        has_sink_tag = contains(U, 'SINK');
        s_here = extract_sink_from_name(U);   % NaN if no SINK tag
        score = 0;
        if isnan(s_here)
            % base case: score higher when the user asked for the "default" ~150
            if abs(sink_target - 150) < 1, score = 5; else, score = 1; end
        else
            score = 5 - min(abs(s_here - sink_target), 5);   % exact -> 5
        end
        % small bonus for identical wells set (Field present)
        if isfield(CASES.(cKeys{k}).cols, 'Field'), score = score + 0.1; end
        if score > best_score, best_score = score; best = cKeys{k}; end
    end
    if isempty(best), return; end
    picked = CASES.(best);

    % --- pull B,C,D,E per-well time series
    need = {'Well_B','Well_C','Well_D','Well_E'};
    cols_out = zeros(4,4);   % rows wells, cols BHP,Gas,THP,Water
    for iw = 1:4
        ikey = matlab.lang.makeValidName(need{iw});
        if ~isfield(picked.cols, ikey), return; end
        entry = picked.cols.(ikey);
        for ip = 1:4
            pk_list = {'BHP','Gas','THP','Water'};   % MATLAB cannot index a literal directly
            pk = pk_list{ip};
            if ~isfield(entry, pk), return; end
            cols_out(iw, ip) = entry.(pk);
        end
    end

    t=[]; B=[]; G=[]; T=[]; Wt=[];
    for r = 5:nR
        d = raw{r,1};
        if ~(isnumeric(d) || isdatetime(d)), continue; end
        row_bhp = cell2mat_safe(raw(r, cols_out(:,1)));
        row_gas = cell2mat_safe(raw(r, cols_out(:,2)));
        row_thp = cell2mat_safe(raw(r, cols_out(:,3)));
        row_wat = cell2mat_safe(raw(r, cols_out(:,4)));
        if any(isnan(row_gas)) || row_gas(1) < 1, continue; end
        if isdatetime(d)
            tt = days(d - start_dt);
        else
            tt = days(datetime(d, 'ConvertFrom', 'excel') - start_dt);
        end
        t(end+1,1)  = tt;      %#ok<AGROW>
        B(end+1,:)  = row_bhp; %#ok<AGROW>
        G(end+1,:)  = row_gas; %#ok<AGROW>
        T(end+1,:)  = row_thp; %#ok<AGROW>
        Wt(end+1,:) = row_wat; %#ok<AGROW>
    end
    if isempty(t), return; end
    IAM.ok = true; IAM.t_days = t; IAM.BHP = B; IAM.Gas = G; IAM.THP = T; IAM.Water = Wt;
    IAM.matched_case = picked.name;
end

% -- BLOCK parser: diameters stacked vertically (legacy layout) ------------
function IAM = load_iam_block_stacked(raw, D_target, start_dt)
    IAM = struct('ok', false, 't_days', [], 'BHP', [], 'Gas', [], ...
                 'THP', [], 'Water', [], 'matched_case', '');
    nR = size(raw, 1);
    tagA = sprintf('_%g_INCH', D_target);
    tagB = sprintf('_%d_INCH', round(D_target));
    tRow = -1;
    for r = 1:nR
        c = raw{r,1};
        if ischar(c) || isstring(c)
            cu = upper(char(c));
            if contains(cu, upper(tagA)) || contains(cu, upper(tagB))
                tRow = r; break;
            end
        end
    end
    if tRow < 0, return; end
    dStart = tRow + 3;
    t=[]; B=[]; G=[]; T=[]; Wt=[];
    for r = dStart:nR
        d = raw{r,1};
        if ~(isnumeric(d) || isdatetime(d))
            if (ischar(d) || isstring(d)), break; end
            continue;
        end
        rowvals = cell2mat_safe(raw(r, 2:17));
        if numel(rowvals) < 16 || any(isnan(rowvals(1:16))), continue; end
        if rowvals(2) < 1, continue; end
        if isdatetime(d)
            tt = days(d - start_dt);
        else
            tt = days(datetime(d,'ConvertFrom','excel') - start_dt);
        end
        t(end+1,1)  = tt; %#ok<AGROW>
        B(end+1,:)  = rowvals([1 5 9 13]);   %#ok<AGROW>
        G(end+1,:)  = rowvals([2 6 10 14]);  %#ok<AGROW>
        T(end+1,:)  = rowvals([3 7 11 15]);  %#ok<AGROW>
        Wt(end+1,:) = rowvals([4 8 12 16]);  %#ok<AGROW>
    end
    if isempty(t), return; end
    IAM.ok = true; IAM.t_days = t; IAM.BHP = B; IAM.Gas = G; IAM.THP = T; IAM.Water = Wt;
    IAM.matched_case = sprintf('%g_INCH block', D_target);
end

% property name in row 3 -> short key
function k = property_key(prop)
    p = lower(strtrim(char(prop)));
    switch p
        case 'gas production rate',   k = 'Gas';
        case 'water production rate', k = 'Water';
        case 'bottom hole pressure',  k = 'BHP';
        case 'tubing head pressure',  k = 'THP';
        otherwise, k = '';   % ignore WGR, other
    end
end

% pull a numeric sink value from a case name like "..._SINK100_..."; NaN if
% the name has no SINK tag (base case).
function s = extract_sink_from_name(nameUpper)
    tok = regexp(nameUpper, 'SINK(\d+)', 'tokens', 'once');
    if isempty(tok), s = NaN; else, s = str2double(tok{1}); end
end

function v = cell2mat_safe(c)
    v = nan(1, numel(c));
    for k = 1:numel(c)
        x = c{k};
        if isnumeric(x) && ~isempty(x), v(k) = double(x); end
    end
end

function s = ternary_str(cond, a, b)
    if cond, s = a; else, s = b; end
end

% ---- Trunkline parameters: 95 km, 60 km flat then 35 km rising 1,000 m ----
function EP = pipeline_params(D_trunk_in)
    % trunkline inner diameter [inch] is a caller-supplied parameter
    D_in_inch = D_trunk_in;
    D_m       = D_in_inch * 0.0254;
    A_pipe    = pi * D_m^2 / 4;
    roughness = 0.00002286;
    N_steps  = 200;
    L_total  = 95000;  L_flat = 60000;  L_uphill = 35000;  dH_total = 1000;
    dx       = L_total / N_steps;

    elev_per_step = zeros(1, N_steps);
    for i = 1:N_steps
        x0 = (i-1)*dx;  x1 = i*dx;
        h0 = max(0, min(x0-L_flat, L_uphill)) / L_uphill * dH_total;
        h1 = max(0, min(x1-L_flat, L_uphill)) / L_uphill * dH_total;
        elev_per_step(i) = h1 - h0;
    end

    R_gas  = 8.3144;  MW_gas = 16.04e-3;  Tc = 190.56;  Pc = 45.99e5;  om = 0.011;
    Cp_gas = 2350;
    rho_w  = 1.02 * 1000;  mu_w = 1.0e-3;  sigma = 0.060;
    P_sc   = 101325.0;  T_sc = 288.15;
    rho_gas_sc = (P_sc * MW_gas) / (R_gas * T_sc);
    g = 9.80665;

    % Prescribed temperature profile: flat 0-60km at T_in, linear to T_out 60-95km
    T_in_K  = 10 + 273.15;
    T_out_K = 3  + 273.15;
    x_nodes = linspace(0, L_total, N_steps+1);
    T_profile_K = zeros(1, N_steps+1);
    for ii = 1:N_steps+1
        xi = x_nodes(ii);
        if xi <= L_flat
            T_profile_K(ii) = T_in_K;
        else
            frac = (xi - L_flat) / L_uphill;
            T_profile_K(ii) = T_in_K + frac * (T_out_K - T_in_K);
        end
    end

    EP.D = D_m;  EP.A = A_pipe;  EP.eps = roughness;
    EP.Tc = Tc;  EP.Pc = Pc;  EP.om = om;
    EP.R = R_gas;  EP.MW = MW_gas;  EP.Cp = Cp_gas;
    EP.rho_w = rho_w;  EP.mu_w = mu_w;  EP.sig = sigma;
    EP.P_sc = P_sc;  EP.T_sc = T_sc;  EP.rho_gsc = rho_gas_sc;
    EP.g = g;  EP.N = N_steps;  EP.dx = dx;
    EP.dh = elev_per_step;  EP.T_profile = T_profile_K;
end

% ---- Well-to-manifold FLOWLINE builder (12 in, horizontal, length L_m) --
% Reuses the same pipeline_engine physics (Beggs & Brill, PR EOS) but with a
% 12" diameter, ZERO elevation change (flow wells->manifold is horizontal),
% an isothermal profile, and a caller-supplied length.
function EP = flowline_params(L_m)
    D_in_inch = 12;                       % <-- 12" gathering flowlines
    D_m       = D_in_inch * 0.0254;
    A_pipe    = pi * D_m^2 / 4;
    roughness = 0.00002286;               % same wall roughness as main line
    N_steps   = 50;
    L_total   = max(L_m, 1);
    dx        = L_total / N_steps;

    elev_per_step = zeros(1, N_steps);    % horizontal: no elevation change

    R_gas  = 8.3144;  MW_gas = 16.04e-3;  Tc = 190.56;  Pc = 45.99e5;  om = 0.011;
    Cp_gas = 2350;
    rho_w  = 1.02 * 1000;  mu_w = 1.0e-3;  sigma = 0.060;
    P_sc   = 101325.0;  T_sc = 288.15;
    rho_gas_sc = (P_sc * MW_gas) / (R_gas * T_sc);
    g = 9.80665;

    % Isothermal flowline at 10 C (short horizontal tie-ins)
    T_line_K = 10 + 273.15;
    T_profile_K = repmat(T_line_K, 1, N_steps+1);

    EP.D = D_m;  EP.A = A_pipe;  EP.eps = roughness;
    EP.Tc = Tc;  EP.Pc = Pc;  EP.om = om;
    EP.R = R_gas;  EP.MW = MW_gas;  EP.Cp = Cp_gas;
    EP.rho_w = rho_w;  EP.mu_w = mu_w;  EP.sig = sigma;
    EP.P_sc = P_sc;  EP.T_sc = T_sc;  EP.rho_gsc = rho_gas_sc;
    EP.g = g;  EP.N = N_steps;  EP.dx = dx;
    EP.dh = elev_per_step;  EP.T_profile = T_profile_K;
end

% =========================================================================
% FLOWLINE WRAPPER A: THP -> manifold (forward march, one well's 12" line)
%   THP_bar : flowline inlet (tubing head) pressure [bar]
%   Qg_MSm3d: this well's gas rate [million std m3/day]
%   WGR     : bbl/MMSCF (this well)
%   L_m     : flowline length [m]
% Returns manifold-side pressure [bar] (NaN if pressure collapses)
% =========================================================================
function man_bar = flowline_THP_to_manifold(THP_bar, Qg_MSm3d, WGR, L_m)
    if Qg_MSm3d < 1e-6 || THP_bar < 1
        man_bar = max(1, THP_bar - 1);
        return;
    end
    EP = flowline_params(L_m);
    is_dry = (WGR == 0);
    Qg_sc    = Qg_MSm3d * 1e6 / 86400;
    Qw_bbl_d = WGR * (Qg_MSm3d * 35.3147);
    Qw_sc    = Qw_bbl_d * 0.158987 / 86400;
    [P_end, ~, ~, ~] = pipeline_engine(THP_bar*1e5, Qg_sc, Qw_sc, EP, is_dry);
    if isfinite(P_end) && P_end > 1.05e5
        man_bar = P_end / 1e5;
    else
        man_bar = NaN;
    end
end

% =========================================================================
% FLOWLINE WRAPPER B: manifold -> THP (backward, bisection on flowline inlet)
%   Given the common manifold pressure and this well's rate, find the tubing
%   head pressure required at the flowline inlet so it arrives at man_bar.
% =========================================================================
function THP_bar = flowline_manifold_to_THP(man_bar, Qg_MSm3d, WGR, L_m)
    if Qg_MSm3d < 1e-6 || man_bar < 1
        THP_bar = man_bar + 1;
        return;
    end
    EP = flowline_params(L_m);
    is_dry = (WGR == 0);
    Qg_sc    = Qg_MSm3d * 1e6 / 86400;
    Qw_bbl_d = WGR * (Qg_MSm3d * 35.3147);
    Qw_sc    = Qw_bbl_d * 0.158987 / 86400;
    P_target = man_bar * 1e5;

    [P_chk, ~, ~, ~] = pipeline_engine(600e5, Qg_sc, Qw_sc, EP, is_dry);
    if P_chk < P_target
        THP_bar = NaN;   % infeasible even at 600 bar inlet
        return;
    end
    P_low = P_target * 1.0001;  P_high = 600e5;  Pin_try = P_high;
    for iter = 1:60
        Pin_try = 0.5*(P_low + P_high);
        [P_calc, ~, ~, ~] = pipeline_engine(Pin_try, Qg_sc, Qw_sc, EP, is_dry);
        if P_calc < P_target, P_low = Pin_try; else, P_high = Pin_try; end
        if abs(P_calc - P_target)/P_target < 1e-6, break; end
    end
    THP_bar = Pin_try / 1e5;
end
% =========================================================================
% TRUNKLINE WRAPPER A: manifold -> sink (forward march)
% =========================================================================
function sink_bar = calc_sink_from_manifold(manifold_bar, Q_MSm3d, WGR, D_trunk_in)
    if Q_MSm3d < 0.01 || manifold_bar < 1
        sink_bar = max(1, manifold_bar - 5);
        return;
    end
    EP = pipeline_params(D_trunk_in);
    is_dry = (WGR == 0);
    Qg_sc    = Q_MSm3d * 1e6 / 86400;                    % m3/s std
    Qw_bbl_d = WGR * (Q_MSm3d * 35.3147);                % bbl/d  (MSm3/d -> MMscf/d via 35.3147)
    Qw_sc    = Qw_bbl_d * 0.158987 / 86400;              % m3/s
    [P_end, ~, ~, ~] = pipeline_engine(manifold_bar*1e5, Qg_sc, Qw_sc, EP, is_dry);
    if isfinite(P_end) && P_end > 1.05e5
        sink_bar = P_end / 1e5;
    else
        sink_bar = NaN;   % pressure collapsed along the line
    end
end

% =========================================================================
% TRUNKLINE WRAPPER B: sink -> manifold (backward march, bisection on the
% inlet pressure)
% =========================================================================
function manifold_bar = calc_manifold_from_sink(sink_bar, Q_MSm3d, WGR, D_trunk_in)
    if Q_MSm3d < 0.01 || sink_bar < 1
        manifold_bar = sink_bar + 5;
        return;
    end
    EP = pipeline_params(D_trunk_in);
    is_dry = (WGR == 0);
    Qg_sc    = Q_MSm3d * 1e6 / 86400;
    Qw_bbl_d = WGR * (Q_MSm3d * 35.3147);
    Qw_sc    = Qw_bbl_d * 0.158987 / 86400;
    P_target = sink_bar * 1e5;

    % Feasibility: at 600 bar inlet, is outlet >= target?
    [P_chk, ~, ~, ~] = pipeline_engine(600e5, Qg_sc, Qw_sc, EP, is_dry);
    if P_chk < P_target
        manifold_bar = NaN;   % infeasible even at 600 bar
        return;
    end
    P_low = P_target * 1.0001;  P_high = 600e5;  Pin_try = P_high;
    for iter = 1:80
        Pin_try = 0.5*(P_low + P_high);
        [P_calc, ~, ~, ~] = pipeline_engine(Pin_try, Qg_sc, Qw_sc, EP, is_dry);
        if P_calc < P_target, P_low = Pin_try; else, P_high = Pin_try; end
        if abs(P_calc - P_target)/P_target < 1e-6, break; end
    end
    manifold_bar = Pin_try / 1e5;
end



% =========================================================================
% =========================================================================
%  PIPELINE PHYSICS CORE
% =========================================================================
% =========================================================================

function [P_end, P_vec, Hl_vec, Rg_vec] = pipeline_engine(P_in, Qg_sc, Qw_sc, EP, is_dry)

    N   = EP.N;   dx = EP.dx;
    D   = EP.D;   A  = EP.A;   eps = EP.eps;   g = EP.g;

    P_vec  = zeros(1, N+1);
    Hl_vec = zeros(1, N);
    Rg_vec = zeros(1, N);

    P        = P_in;
    P_vec(1) = P;

    G = (EP.rho_gsc * Qg_sc) / A;

    for i = 1:N
        dh = EP.dh(i);

        if P < 1.05e5
            P_end = 1.0e3;
            return
        end

        T_i   = EP.T_profile(i);
        T_i1  = EP.T_profile(i+1);
        T_avg = (T_i + T_i1) / 2;

        theta_deg = atand(dh / dx);

        if is_dry
            [~, rho_i, mu_i] = gas_pvt(P, T_i, EP.Tc, EP.Pc, EP.om, EP.R, EP.MW);
            Re_g = max(G * D / mu_i, 1);
            f_sp = moody_f(Re_g, eps, D);

            dPdz_fric_0 = f_sp * G^2 / (2*D * rho_i);
            dPdz_grav_0 = rho_i * g * sind(theta_deg);
            P_out_0     = max(P - (dPdz_fric_0 + dPdz_grav_0)*dx, 1.05e5);

            P_avg           = (P + P_out_0) / 2;
            [~, rho_avg, ~] = gas_pvt(P_avg, T_avg, EP.Tc, EP.Pc, EP.om, EP.R, EP.MW);

            dPdz_fric = f_sp * G^2 / (2*D * rho_avg);
            dPdz_grav = rho_avg * g * sind(theta_deg);
            dP_step   = (dPdz_fric + dPdz_grav) * dx;

            Hl_vec(i) = 0;
            Rg_vec(i) = 3;
        else
            [Z_i, rho_g_i, mu_g_i] = gas_pvt(P, T_i, EP.Tc, EP.Pc, EP.om, EP.R, EP.MW);

            Bg_i  = (EP.P_sc / P)    * (T_i  / EP.T_sc) * Z_i;
            v_sg  = Qg_sc * Bg_i / A;
            v_sl  = Qw_sc           / A;
            v_m   = v_sg + v_sl;
            CL    = v_sl / max(v_m, 1e-12);

            [Hl, regime] = bb_holdup(v_sl, v_sg, v_m, CL, D, EP.sig, ...
                EP.rho_w, rho_g_i, EP.mu_w, mu_g_i, g, theta_deg);

            rho_mix = EP.rho_w * Hl  + rho_g_i * (1-Hl);
            rho_ns  = EP.rho_w * CL  + rho_g_i * (1-CL);
            mu_ns   = EP.mu_w^CL * mu_g_i^(1-CL);

            Re_m = max(rho_ns * v_m * D / mu_ns, 1);
            f_ns = moody_f(Re_m, eps, D);
            f_tp = bb_friction(f_ns, CL, Hl);

            dPdz_grav_0 = rho_mix * g * sind(theta_deg);
            dPdz_fric_0 = f_tp * rho_ns * v_m^2 / (2*D);
            P_out_0     = max(P - (dPdz_grav_0 + dPdz_fric_0)*dx, 1.05e5);

            P_avg           = (P + P_out_0) / 2;
            [Z2, rho_g2, ~] = gas_pvt(P_avg, T_avg, EP.Tc, EP.Pc, EP.om, EP.R, EP.MW);
            Bg2             = (EP.P_sc/P_avg) * (T_avg/EP.T_sc) * Z2;
            v_sg2           = Qg_sc * Bg2 / A;
            v_m2            = v_sg2 + v_sl;
            CL2             = v_sl / max(v_m2, 1e-12);
            rho_ns2         = EP.rho_w*CL2 + rho_g2*(1-CL2);
            rho_mix2        = EP.rho_w*Hl  + rho_g2*(1-Hl);

            dPdz_grav = rho_mix2 * g * sind(theta_deg);
            dPdz_fric = f_tp * rho_ns2 * v_m2^2 / (2*D);
            dP_step   = (dPdz_grav + dPdz_fric) * dx;

            Hl_vec(i) = Hl;
            Rg_vec(i) = regime;
        end

        P          = P - dP_step;
        P_vec(i+1) = P;
    end

    P_end = P_vec(end);
end

% ---- Peng-Robinson EOS + Lee-Gonzalez-Eakin viscosity ------------------
function [Z, rho, mu] = gas_pvt(P, T, Tc, Pc, om, R, MW)
    Tr=T/Tc; kap=0.37464+1.54226*om-0.26992*om^2;
    alpha=(1+kap*(1-sqrt(Tr)))^2;
    a=0.45724*(R^2*Tc^2/Pc)*alpha;  b=0.07780*(R*Tc/Pc);
    Ap=a*P/(R*T)^2;  Bp=b*P/(R*T);
    c=[1,-(1-Bp),(Ap-3*Bp^2-2*Bp),-(Ap*Bp-Bp^2-Bp^3)];
    zr=roots(c);
    vld=real(zr(abs(imag(zr))<1e-6 & real(zr)>0.05));
    if isempty(vld), Z=1; else, Z=max(vld); end
    rho=P*MW/(Z*R*T);
    MWg=MW*1000; rho_gcc=rho/1000; TR=T*1.8;
    K_=((9.4+0.02*MWg)*TR^1.5)/(209+19*MWg+TR);
    X_=3.5+986/TR+0.01*MWg; Y_=2.4-0.2*X_;
    mu=1e-4*K_*exp(X_*rho_gcc^Y_)*1e-3;
end

% ---- Colebrook-White friction factor ------------------------------------
function f = moody_f(Re, eps, D)
    if Re < 2100
        f = 64/max(Re,1);
    else
        f = 0.25/(log10(eps/(3.7*D)+5.74/Re^0.9))^2;
        for j=1:5
            f=(-2*log10(eps/(3.7*D)+2.51/(Re*sqrt(f))))^-2;
        end
    end
end

% ---- Beggs & Brill Revised holdup + regime map --------------------------
function [Hl, regime] = bb_holdup(v_sl, v_sg, v_m, CL, D, sig, ...
                                   rho_l, rho_g, mu_l, mu_g, g, theta_deg)
    global P1_BB_VARIANT
    if isempty(P1_BB_VARIANT), bbv = 2; else, bbv = P1_BB_VARIANT; end
    Fr     = v_m^2 / (g*D);
    CL_map = max(CL, 1e-4);

    L1 = 316      * CL_map^0.302;
    L2 = 9.252e-4 * CL_map^(-2.4684);
    L3 = 0.10     * CL_map^(-1.4516);
    L4 = 0.5      * CL_map^(-6.738);

    if CL_map < 0.01
        if Fr < L1, regime=1; else, regime=3; end
    elseif Fr < L2,  regime=1;
    elseif Fr <= L3, regime=4;
    elseif (CL_map<0.4 && Fr>L3 && Fr<=L1) || (CL_map>=0.4 && Fr>L3 && Fr<=L4)
        regime=2;
    else, regime=3;
    end
    if theta_deg >= 0, pay = 0.924; else, pay = 0.685; end   % Payne et al. (1979)

    switch regime
        case 1, a=0.930; b=0.4846; c=0.0868;
        case 2, a=0.845; b=0.5351; c=0.0173;
        case 3, a=1.065; b=0.5824; c=0.0609;
        case 4
            w    = max(0, min(1, (L3-Fr)/max(L3-L2, 1e-12)));
            Hl0s = min(max(0.930*CL^0.4846/max(Fr^0.0868,1e-9), CL), 1);
            Hl0i = min(max(0.845*CL^0.5351/max(Fr^0.0173,1e-9), CL), 1);
            if bbv == 0
                Hl0  = w*Hl0s + (1-w)*Hl0i;
                Hl   = payne_corr(Hl0,CL,v_sl,v_m,D,rho_l,sig,g,theta_deg,regime);
            else
                Hls = min(max(payne_corr(Hl0s,CL,v_sl,v_m,D,rho_l,sig,g,theta_deg,1),0),1);
                Hli = payne_corr(Hl0i,CL,v_sl,v_m,D,rho_l,sig,g,theta_deg,2);
                if bbv >= 2, Hli = max(pay*Hli, CL); end
                Hli = min(max(Hli,0),1);
                Hl  = w*Hls + (1-w)*Hli;
            end
            Hl   = min(max(Hl,0),1);
            return
    end

    Hl0 = a * CL^b / max(Fr^c, 1e-9);
    Hl0 = min(max(Hl0, CL), 1.0);
    Hl  = payne_corr(Hl0,CL,v_sl,v_m,D,rho_l,sig,g,theta_deg,regime);
    if regime == 2 && bbv >= 2, Hl = max(pay*Hl, CL); end
    Hl  = min(max(Hl,0), 1.0);
end

% ---- Payne et al. (1979) inclination correction -------------------------
function Hl = payne_corr(Hl0, CL, v_sl, v_m, D, rho_l, sig, g, theta_deg, regime)
    theta = deg2rad(theta_deg);
    NLv   = v_sl * (rho_l/max(g*sig,1e-12))^0.25;
    Fr    = v_m^2 / (g*D);

    if theta_deg >= 0
        switch regime
            case 1, e1=0.011; e2=-3.768; e3=3.539;   e4=-1.614;
            case 2, e1=2.96;  e2=0.305;  e3=-0.4473; e4=0.0978;
            case 3, Hl=Hl0; return;
            otherwise, e1=0.011; e2=-3.768; e3=3.539; e4=-1.614;
        end
    else
        e1=4.70; e2=-0.3692; e3=0.1244; e4=-0.5056;   % Beggs & Brill downhill coefficients
    end

    arg = e1 * max(CL,1e-8)^e2 * max(NLv,1e-8)^e3 * max(Fr,1e-8)^e4;

    if arg > 1.0
        C = min((1-CL) * log(arg), bb_C_cap());
    else
        C = 0.0;
    end
    psi = 1 + C*(sin(1.8*theta) - sin(1.8*theta)^3/3);
    Hl  = psi * Hl0;
end

% ---- B&B two-phase friction multiplier (S-factor) ----------------------
function f_tp = bb_friction(f_ns, CL, Hl)
    if CL > 1e-6 && Hl > CL
        y = CL / max(Hl^2, 1e-12);
        if y > 1.0 && y < 1.2
            S = log(2.2*y - 1.2);
        else
            lny = log(max(y,1e-12));
            den = -0.0523 + 3.182*lny - 0.8725*lny^2 + 0.01853*lny^4;
            if abs(den)<1e-10, S=0; else, S=lny/den; end
        end
        f_tp = min(f_ns*exp(S), 10*f_ns);
    else
        f_tp = f_ns;
    end
end


% =========================================================================
% HELPER FUNCTIONS
% =========================================================================
% Upper limit on the Beggs & Brill inclination coefficient C.
%   Inf : no limit (as in the paper; matches PIPESIM hold-up on the 1.6 deg rise)
%   2.5 : a common cap on C
function c = bb_C_cap()
    global P1_C_CAP
    if isempty(P1_C_CAP), c = Inf; else, c = P1_C_CAP; end
end

% Largest finite value (works in MATLAB and Octave).
function m = nanmax_(v)
    v = v(isfinite(v));
    if isempty(v), m = NaN; else, m = max(v); end
end

% Choke split: rates q (sum = Qt where possible)
% proportional to the rates the network allowed (qn), each well <= min(qn, cap).
function q = choke_split(qn, Qt, cap)
    qn = max(qn(:), 0);
    ub = min(qn, cap);
    if sum(ub) <= Qt || sum(qn) <= 0
        q = ub;
        return;
    end
    lo = 0;  hi = 1;                        % q = min(ub, s*qn), find s
    for it = 1:100
        s = 0.5*(lo + hi);
        if sum(min(ub, s*qn)) > Qt, hi = s; else, lo = s; end
        if hi - lo < 1e-12, break; end
    end
    q = min(ub, lo*qn);
    q = q * (Qt/max(sum(q), eps));          % tidy the last few scm/d
    q = min(q, ub);
end

% -------------------------------------------------------------------------
% TRUNKLINE PROFILE: pressure, temperature,
% hold-up and velocities along the trunkline for one operating point, every
% dx_out metres. Erosional velocity on the no-slip density (as PIPESIM).
% -------------------------------------------------------------------------
function S = trunk_profile(manifold_bar, Q_MSm3d, WGR, D_trunk_in, dx_out)
    EP     = pipeline_params(D_trunk_in);
    is_dry = (WGR == 0);
    Qg_sc    = Q_MSm3d * 1e6 / 86400;
    Qw_bbl_d = WGR * (Q_MSm3d * 35.3147);
    Qw_sc    = Qw_bbl_d * 0.158987 / 86400;
    [~, P_vec, Hl_vec, ~] = pipeline_engine(manifold_bar*1e5, Qg_sc, Qw_sc, EP, is_dry);

    N  = EP.N;   A = EP.A;
    xn = (0:N) * EP.dx;                      % horizontal distance of the engine nodes [m]
    zn = [0, cumsum(EP.dh)];                 % elevation above the manifold [m]
    xo = 0:dx_out:xn(end);                   % output points: every dx_out metres
    if abs(xo(end) - xn(end)) > 1e-6, xo(end+1) = xn(end); end
    nk = numel(xo);

    S.x_km = xo'/1000;
    S.z_m  = interp1(xn, zn, xo)';
    [S.P_bar, S.T_C, S.Hl, S.CL, S.vsg, S.vsl, S.vm, S.vg, S.vl, ...
        S.rho_g, S.rho_m, S.rho_ns, S.v_eros, S.v_eros_slip, S.regime] = deal(NaN(nk,1));
    S.regime_txt = repmat({''}, nk, 1);
    names = {'segregated', 'intermittent', 'distributed', 'transition'};

    ok_line = all(P_vec > 1.05e5);
    for j = 1:nk
        x   = xo(j);
        seg = min(floor(x/EP.dx + 1e-9) + 1, N);          % segment that holds x
        P   = interp1(xn, P_vec, x);
        T   = interp1(xn, EP.T_profile, x);
        if ~(P > 1.05e5) || (~ok_line && seg >= find(P_vec <= 1.05e5, 1) - 1)
            continue;                                       % line collapsed here
        end
        theta = atand(EP.dh(seg) / EP.dx);
        [Z, rho_g, mu_g] = gas_pvt(P, T, EP.Tc, EP.Pc, EP.om, EP.R, EP.MW);
        Bg   = (EP.P_sc/P) * (T/EP.T_sc) * Z;
        vsg  = Qg_sc * Bg / A;
        vsl  = Qw_sc / A;
        vm   = vsg + vsl;
        CL   = vsl / max(vm, 1e-12);
        if is_dry
            Hl = 0;  reg = 0;
        else       % same Beggs & Brill + Payne hold-up as the engine, at this point
            [Hl, reg] = bb_holdup(vsl, vsg, vm, CL, EP.D, EP.sig, EP.rho_w, rho_g, ...
                                  EP.mu_w, mu_g, EP.g, theta);
        end
        rho_m = EP.rho_w*Hl + rho_g*(1-Hl);
        S.P_bar(j) = P/1e5;          S.T_C(j)   = T - 273.15;
        S.Hl(j)    = Hl;             S.CL(j)    = CL;
        S.vsg(j)   = vsg;            S.vsl(j)   = vsl;     S.vm(j) = vm;
        S.vg(j)    = vsg / max(1-Hl, 1e-9);
        if Hl > 0, S.vl(j) = vsl / Hl; end
        S.rho_g(j) = rho_g;          S.rho_m(j) = rho_m;
        rho_ns = EP.rho_w*CL + rho_g*(1-CL);           % no-slip density (as PIPESIM)
        S.rho_ns(j) = rho_ns;
        S.v_eros(j) = 122 / sqrt(max(rho_ns, 1e-6));    % API RP 14E, C = 100, SI units, no-slip
        S.v_eros_slip(j) = 122 / sqrt(max(rho_m, 1e-6)); % for reference: slip density
        S.regime(j) = reg;
        if reg >= 1 && reg <= 4, S.regime_txt{j} = names{reg}; else, S.regime_txt{j} = 'single-phase gas'; end
    end

    S.P_in_bar   = manifold_bar;
    S.P_out_bar  = P_vec(end)/1e5;
    if ~ok_line, S.P_out_bar = NaN; end
    S.T_in_C     = EP.T_profile(1) - 273.15;
    S.T_out_C    = EP.T_profile(end) - 273.15;
    S.Qw_line_m3d = Qw_sc * 86400;
    S.WGR_m3_per_MMm3 = S.Qw_line_m3d / max(Q_MSm3d, 1e-9);
    S.liquid_inventory_m3 = sum(Hl_vec) * A * EP.dx;   % water held up in the whole line (engine segments)
    S.L_km  = xn(end)/1000;
    S.D_in  = D_trunk_in;
end

% -------------------------------------------------------------------------
% Write the trunkline profiles: one
% workbook for hold-up, one for velocity; Overview sheet + one sheet per date.
% -------------------------------------------------------------------------
function write_trunk_profiles(TPc, hu_file, ve_file, D_trunk)
    if exist(hu_file, 'file'), delete(hu_file); end
    if exist(ve_file, 'file'), delete(ve_file); end
    n = numel(TPc);
    ovH = cell(n+1, 10);  ovV = cell(n+1, 10);
    ovH(1,:) = {'Date', 'Years', 'Phase', 'Gas_rate_MMscm_d', 'Water_rate_m3_d', ...
                'Inlet_P_manifold_bar', 'Outlet_P_sink_bar', 'Liquid_inventory_m3', 'Max_holdup', 'Mean_holdup'};
    ovV(1,:) = {'Date', 'Years', 'Phase', 'Gas_rate_MMscm_d', 'Water_rate_m3_d', ...
                'Inlet_P_manifold_bar', 'Outlet_P_sink_bar', 'Max_mixture_velocity_m_s', 'Min_mixture_velocity_m_s', 'Max_v_over_ve_noslip'};
    for i = 1:n
        S = TPc{i};
        d = char(string(S.date, 'yyyy-MM-dd'));
        common = {d, S.years, S.phase, S.Qg_field_MMscmd, S.Qw_line_m3d, S.P_in_bar, S.P_out_bar};
        ovH(i+1,:) = [common, {S.liquid_inventory_m3, nanmax_(S.Hl), mean(S.Hl(isfinite(S.Hl)))}];
        ovV(i+1,:) = [common, {nanmax_(S.vm), min(S.vm(isfinite(S.vm))), nanmax_(S.vm ./ S.v_eros)}];
    end
    writecell(ovH, hu_file, 'Sheet', 'Overview');
    writecell(ovV, ve_file, 'Sheet', 'Overview');
    for i = 1:n
        S  = TPc{i};
        sh = char(string(S.date, 'yyyy-MM-dd'));
        info = {
            'Date',                            sh;
            'Years from start',                S.years;
            'Phase',                           S.phase;
            'Sink pressure (bar)',             S.floor;
            'Gas rate (MMscm/d)',              S.Qg_field_MMscmd;
            'Water rate (m3/d)',               S.Qw_line_m3d;
            'WGR (m3 per 1e6 m3)',             S.WGR_m3_per_MMm3;
            'Inlet pressure, manifold (bar)',  S.P_in_bar;
            'Outlet pressure, sink (bar)',     S.P_out_bar;
            'Inlet / outlet temperature (C)',  sprintf('%.1f / %.1f', S.T_in_C, S.T_out_C);
            'Trunkline ID (in) / length (km)', sprintf('%g / %g', D_trunk, S.L_km)};
        infoH = [info; {'Liquid inventory in the line (m3)', S.liquid_inventory_m3}];
        tH = table(S.x_km, S.z_m, S.P_bar, S.T_C, S.Hl, S.CL, S.rho_m, S.regime_txt, ...
            'VariableNames', {'Distance_km', 'Elevation_m', 'Pressure_bar', 'Temperature_C', ...
                              'Liquid_holdup', 'NoSlip_holdup', 'Mixture_density_kg_m3', 'Flow_regime'});
        writecell(infoH, hu_file, 'Sheet', sh, 'Range', 'A1');
        writetable(tH, hu_file, 'Sheet', sh, 'Range', sprintf('A%d', size(infoH,1) + 3));
        infoV = [info; {'Max mixture velocity / erosional, no-slip (-)', nanmax_(S.vm ./ S.v_eros)}];
        tV = table(S.x_km, S.z_m, S.P_bar, S.vsg, S.vsl, S.vm, S.vg, S.vl, S.rho_g, S.rho_ns, S.v_eros, S.vm ./ S.v_eros, ...
            'VariableNames', {'Distance_km', 'Elevation_m', 'Pressure_bar', 'Gas_superficial_m_s', ...
                              'Water_superficial_m_s', 'Mixture_velocity_m_s', 'Gas_actual_m_s', ...
                              'Water_actual_m_s', 'Gas_density_kg_m3', 'NoSlip_density_kg_m3', ...
                              'Erosional_velocity_noslip_m_s', 'EVR_noslip'});
        writecell(infoV, ve_file, 'Sheet', sh, 'Range', 'A1');
        writetable(tV, ve_file, 'Sheet', sh, 'Range', sprintf('A%d', size(infoV,1) + 3));
    end
end
