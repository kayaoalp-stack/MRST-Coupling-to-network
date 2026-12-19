function [Pin_bar, inventory_m3, prof] = trunkline_inlet_pressure(Pout_bar, Qg_MMscmd, WGR, D_in, isothermal)
% TRUNKLINE_INLET_PRESSURE  Inlet pressure of the trunkline of the paper for a
% given outlet pressure, gas rate and water-gas ratio (Section 2.3).
%   Pout_bar   outlet (sink) pressure, bar
%   Qg_MMscmd  gas rate, 10^6 sm3/d
%   WGR        water-gas ratio, STB/MMscf
%   D_in       inner diameter, in
%   isothermal true (default): 10 C along the line, as in the PIPESIM
%              comparison; false: 10 C, falling to 3 C on the rise, as in
%              the coupled model
% The pipe-flow functions below are copies of the local functions of
% MRST_Coupled_Network.m (revised Beggs & Brill with the Payne factor,
% Peng-Robinson methane, Moody friction), with the same settings as the paper.
% Returns NaN when the outlet pressure cannot be reached with an inlet
% pressure of 600 bar or less.
% inventory_m3 is the liquid hold-up volume summed over the segments; it is
% within 0.2% of the profile-based values of the paper.
if nargin < 5 || isempty(isothermal), isothermal = true; end
global P1_C_CAP P1_BB_VARIANT
P1_C_CAP = Inf;  P1_BB_VARIANT = 2;
EP = pipeline_params(D_in);
if isothermal, EP.T_profile(:) = 283.15; end
is_dry = (WGR == 0);
Qg_sc = Qg_MMscmd*1e6/86400;
Qw_sc = WGR*(Qg_MMscmd*35.3147)*0.158987/86400;
P_target = Pout_bar*1e5;
P_chk = pipeline_engine(600e5, Qg_sc, Qw_sc, EP, is_dry);
if P_chk < P_target
    Pin_bar = NaN;  inventory_m3 = NaN;  prof = [];  return;
end
P_low = P_target*1.0001;  P_high = 600e5;  Pin_try = P_high;
for it = 1:80
    Pin_try = 0.5*(P_low + P_high);
    P_calc = pipeline_engine(Pin_try, Qg_sc, Qw_sc, EP, is_dry);
    if P_calc < P_target, P_low = Pin_try; else, P_high = Pin_try; end
    if abs(P_calc - P_target)/P_target < 1e-6, break; end
end
Pin_bar = Pin_try/1e5;
[~, P_vec, Hl_vec] = pipeline_engine(Pin_try, Qg_sc, Qw_sc, EP, is_dry);
Hl = Hl_vec(:);  Hl(~isfinite(Hl)) = 0;
inventory_m3 = sum(Hl(1:min(end, EP.N)))*EP.A*EP.dx;
prof.x_km = (0:EP.N)'*EP.dx/1000;
prof.P_bar = P_vec(:)/1e5;
end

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

function c = bb_C_cap()
    global P1_C_CAP
    if isempty(P1_C_CAP), c = Inf; else, c = P1_C_CAP; end
end
