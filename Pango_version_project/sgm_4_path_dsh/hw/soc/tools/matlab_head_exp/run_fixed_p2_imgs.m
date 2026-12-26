function run_fixed_p2_imgs()
thisDir=fileparts(mfilename('fullpath')); addpath(fullfile(thisDir,'..','..','..','..','..','..','Verification_model')); addpath(thisDir);
outDir=fullfile(thisDir,'..','..','sim','reports','acceptance_v0p17','matlab_adaptive_p2');
ACC=fullfile(thisDir,'..','..','sim','reports','acceptance_v0p17','matlab_stereoparams_rect_lut');
L=imread(fullfile(ACC,'rect_left_gray.png')); R=imread(fullfile(ACC,'rect_right_gray.png'));
cfg=struct('H',480,'W',640,'D',64,'CBITS',24,'P1',3,'P2',24,'INVALID',48,'conf_thresh',8,'backend_cfg',3,'fill_max_dist',0,'sub_frac_bits',4);
C5L=census_gen(L,2); C5R=census_gen(R,2); C=double(cost_hybrid(C5L,C5R,L,R,cfg,'ad',0.8,24));
for P2=[48 64 96]
 cfgf=cfg; cfgf.P2=P2; [dm,Sm]=sgm_4path_ref(C,cfgf); r=sgm_backend_ref(Sm,cfgf);
 dfin=double(r.disp_final)/16; vis=uint8(255*min(max(dfin/63,0),1)); imwrite(ind2rgb(vis+1,jet(256)),fullfile(outDir,sprintf('fixed_P2_%d_filled.png',P2)));
end
end