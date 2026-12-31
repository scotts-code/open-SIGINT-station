/* Changed for open-SIGINT-station by Tools/vendor_freedv.py: the weights are in a file */
/* Auto generated from checkpoint checkpoint_epoch_100.pth */
/* Copyright (C) 2024 David Rowe. Generated from a model trained with radae
   (https://github.com/drowe67/radae), which is under the same licence.
   SPDX-License-Identifier: BSD-2-Clause -- see LICENSE, and "Model weights"
   and "Licence" in README.md */

#include "config.h"
/* Keep the float weights: Opus's config.h sets DISABLE_DEBUG_FLOAT, which would
   leave only the int8 copies of the quantised layers. */
#undef DISABLE_DEBUG_FLOAT

#include "rade_dec_data.h"

#ifndef DUMP_BINARY_WEIGHTS
int init_radedec(RADEDec *model, const WeightArray *arrays, int output_dim) {
    if (linear_init(&model->dec_dense1, arrays, "dec_dense1_bias", NULL, NULL,"dec_dense1_weights_float", NULL, NULL, NULL, 80, 96)) return 1;
    if (linear_init(&model->dec_glu1, arrays, "dec_glu1_bias", "dec_glu1_subias", "dec_glu1_weights_int8","dec_glu1_weights_float", NULL, NULL, "dec_glu1_scale", 96, 96)) return 1;
    if (linear_init(&model->dec_glu2, arrays, "dec_glu2_bias", "dec_glu2_subias", "dec_glu2_weights_int8","dec_glu2_weights_float", NULL, NULL, "dec_glu2_scale", 96, 96)) return 1;
    if (linear_init(&model->dec_glu3, arrays, "dec_glu3_bias", "dec_glu3_subias", "dec_glu3_weights_int8","dec_glu3_weights_float", NULL, NULL, "dec_glu3_scale", 96, 96)) return 1;
    if (linear_init(&model->dec_glu4, arrays, "dec_glu4_bias", "dec_glu4_subias", "dec_glu4_weights_int8","dec_glu4_weights_float", NULL, NULL, "dec_glu4_scale", 96, 96)) return 1;
    if (linear_init(&model->dec_glu5, arrays, "dec_glu5_bias", "dec_glu5_subias", "dec_glu5_weights_int8","dec_glu5_weights_float", NULL, NULL, "dec_glu5_scale", 96, 96)) return 1;
    if (linear_init(&model->dec_output, arrays, "dec_output_bias", NULL, NULL,"dec_output_weights_float", NULL, NULL, NULL, 736, output_dim)) return 1;
    if (linear_init(&model->dec_gru1_input, arrays, "dec_gru1_input_bias", "dec_gru1_input_subias", "dec_gru1_input_weights_int8","dec_gru1_input_weights_float", "dec_gru1_input_weights_idx", NULL, "dec_gru1_input_scale", 96, 288)) return 1;
    if (linear_init(&model->dec_gru1_recurrent, arrays, "dec_gru1_recurrent_bias", "dec_gru1_recurrent_subias", "dec_gru1_recurrent_weights_int8","dec_gru1_recurrent_weights_float", NULL, NULL, "dec_gru1_recurrent_scale", 96, 288)) return 1;
    if (linear_init(&model->dec_gru2_input, arrays, "dec_gru2_input_bias", "dec_gru2_input_subias", "dec_gru2_input_weights_int8","dec_gru2_input_weights_float", "dec_gru2_input_weights_idx", NULL, "dec_gru2_input_scale", 224, 288)) return 1;
    if (linear_init(&model->dec_gru2_recurrent, arrays, "dec_gru2_recurrent_bias", "dec_gru2_recurrent_subias", "dec_gru2_recurrent_weights_int8","dec_gru2_recurrent_weights_float", NULL, NULL, "dec_gru2_recurrent_scale", 96, 288)) return 1;
    if (linear_init(&model->dec_gru3_input, arrays, "dec_gru3_input_bias", "dec_gru3_input_subias", "dec_gru3_input_weights_int8","dec_gru3_input_weights_float", "dec_gru3_input_weights_idx", NULL, "dec_gru3_input_scale", 352, 288)) return 1;
    if (linear_init(&model->dec_gru3_recurrent, arrays, "dec_gru3_recurrent_bias", "dec_gru3_recurrent_subias", "dec_gru3_recurrent_weights_int8","dec_gru3_recurrent_weights_float", NULL, NULL, "dec_gru3_recurrent_scale", 96, 288)) return 1;
    if (linear_init(&model->dec_gru4_input, arrays, "dec_gru4_input_bias", "dec_gru4_input_subias", "dec_gru4_input_weights_int8","dec_gru4_input_weights_float", "dec_gru4_input_weights_idx", NULL, "dec_gru4_input_scale", 480, 288)) return 1;
    if (linear_init(&model->dec_gru4_recurrent, arrays, "dec_gru4_recurrent_bias", "dec_gru4_recurrent_subias", "dec_gru4_recurrent_weights_int8","dec_gru4_recurrent_weights_float", NULL, NULL, "dec_gru4_recurrent_scale", 96, 288)) return 1;
    if (linear_init(&model->dec_gru5_input, arrays, "dec_gru5_input_bias", "dec_gru5_input_subias", "dec_gru5_input_weights_int8","dec_gru5_input_weights_float", "dec_gru5_input_weights_idx", NULL, "dec_gru5_input_scale", 608, 288)) return 1;
    if (linear_init(&model->dec_gru5_recurrent, arrays, "dec_gru5_recurrent_bias", "dec_gru5_recurrent_subias", "dec_gru5_recurrent_weights_int8","dec_gru5_recurrent_weights_float", NULL, NULL, "dec_gru5_recurrent_scale", 96, 288)) return 1;
    if (linear_init(&model->dec_conv1, arrays, "dec_conv1_bias", "dec_conv1_subias", "dec_conv1_weights_int8","dec_conv1_weights_float", NULL, NULL, "dec_conv1_scale", 384, 32)) return 1;
    if (linear_init(&model->dec_conv2, arrays, "dec_conv2_bias", "dec_conv2_subias", "dec_conv2_weights_int8","dec_conv2_weights_float", NULL, NULL, "dec_conv2_scale", 640, 32)) return 1;
    if (linear_init(&model->dec_conv3, arrays, "dec_conv3_bias", "dec_conv3_subias", "dec_conv3_weights_int8","dec_conv3_weights_float", NULL, NULL, "dec_conv3_scale", 896, 32)) return 1;
    if (linear_init(&model->dec_conv4, arrays, "dec_conv4_bias", "dec_conv4_subias", "dec_conv4_weights_int8","dec_conv4_weights_float", NULL, NULL, "dec_conv4_scale", 1152, 32)) return 1;
    if (linear_init(&model->dec_conv5, arrays, "dec_conv5_bias", "dec_conv5_subias", "dec_conv5_weights_int8","dec_conv5_weights_float", NULL, NULL, "dec_conv5_scale", 1408, 32)) return 1;
    return 0;
}
#endif /* DUMP_BINARY_WEIGHTS */
