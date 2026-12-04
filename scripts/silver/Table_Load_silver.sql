/* ============================================================================================================================================

Cust_Info; Data quality checks before loading to silver

1) Check if there are duplicates or nulls in tehe pry key.Review one of the cst_id having more than 1 count to understand the basis.
2)Review shows that when a cell value is updated, customer gets a new cst_create_date making the previous ones invalid.
    Action; rank each customer by the create dates in desc other, so that the most recent date is at the top, and becomes the valid entry
    select only rows with flag_lastdate =1, indicative that each row is unique, and most recent record obtained, doing away with old records
3) Check for unwanted spaces; remove unnecessary spaces to ensure data consistency and uniformity across all records
    E.G where cst_firstname <> TRIM(cst_firstname) --if it returns values, then unwanted spaces exist. clear them using TRIM
4) Normalise the abbreveiated columns from abbreviation to complete words
5) Finally update clean data into silver layer

===========================================================================================================================================================*/
--Usage example of stored procedure; EXEC silver.load_silver

CREATE OR ALTER PROCEDURE silver.load_silver AS
BEGIN
    DECLARE @start_time DATETIME, @end_time DATETIME, @batch_start_time DATETIME, @batch_end_time DATETIME;
    BEGIN TRY
        SET @batch_start_time = GETDATE();
        PRINT '================================================';
        PRINT 'Loading Silver Layer';
        PRINT '================================================';

        PRINT '------------------------------------------------';
        PRINT 'Loading CRM Tables';
        PRINT '------------------------------------------------';

        -- Loading silver.crm_cust_info
        SET @start_time = GETDATE();
        PRINT '>> Truncating Table: silver.crm_cust_info';
        TRUNCATE TABLE silver.crm_cust_info;
        PRINT '>> Inserting Data Into: silver.crm_cust_info';
        INSERT INTO silver.crm_cust_info (
              cst_id,
              cst_key,
              cst_firstname,
              cst_lastname,
              cst_marital_status,
              cst_gndr,
              cst_create_date)

        SELECT cst_id,
               cst_key,
               TRIM (cst_firstname) AS cst_firstname ,
               TRIM (cst_lastname) AS cst_lastname,
               CASE WHEN UPPER(TRIM(cst_marital_status)) = 'S' THEN 'Single' --incase there are values in lowercase, calling it in the upper function ensures they all get picked
                    WHEN UPPER(TRIM(cst_marital_status)) = 'M' THEN 'Married' -- Normalise marital status to readable format as above  also TRIM to remove any spaces
                    ELSE 'n/a'  -- Handling missing data by filling the blanks with a default value
               END AS cst_marital_status,
               CASE WHEN UPPER(TRIM(cst_gndr)) = 'F' THEN 'Female' --incase there are values in lowercase, calling it in the upper function ensures they all get picked
                    WHEN UPPER(TRIM(cst_gndr)) = 'M' THEN 'Male' -- TRIM to remove any spaces
                    ELSE 'n/a'
               END AS cst_gndr,
               cst_create_date
         FROM 
            (Select *, ROW_NUMBER() OVER (PARTITION BY cst_id ORDER BY cst_create_date DESC) as flag_lastdate
                FROM bronze.crm_cust_info 
                    WHERE cst_id IS NOT NULL)t where flag_lastdate =1; -- Select the most recent record per customer

        SET @end_time = GETDATE();
        PRINT '>> Load Duration: ' + CAST(DATEDIFF(SECOND, @start_time, @end_time) AS NVARCHAR) + ' seconds';
        PRINT '>> -------------';

/* ==================================================================================================================================================================

 Prd_Info; Data quality checks before loading to silver

-- 1)Split the values in prd key using the first 5 as Category id to match the id in bronze.erp_px_cat_g1v2 and retaining the rest as prd_key
-- 2)The end dates are mostly wrong, some end dates are earlier than the start date of the same record. Action; make the end date = start date of the next record -1
======================================================================================================================================================================*/

        SET @start_time = GETDATE();
        PRINT '>> Truncating Table: silver.crm_prd_info';
        TRUNCATE TABLE silver.crm_prd_info;
        PRINT '>> Inserting Data Into: silver.crm_prd_info';
        INSERT INTO silver.crm_prd_info (
            prd_id,          
            cat_id,   --Derived column
            prd_key,         
            prd_nm,          
            prd_cost,        
            prd_line,        
            prd_start_dt,    
            prd_end_dt)
    
        SELECT 
               prd_id
              ,REPLACE(SUBSTRING(prd_key,1,5), '-','_') AS cat_id -- replicating the id in bronze.erp_px_cat_g1v2
              ,SUBSTRING(prd_key,7, LEN(prd_key)) AS prd_key -- As the count of the characters is dynamic, use the full len, bcz the remaning count can not be more than total length.
              ,prd_nm
              ,ISNULL (prd_cost,0) AS prd_cost --changing null values to 0, will help aggregration of column when required.
              ,CASE WHEN UPPER(TRIM(prd_line)) = 'M' THEN 'Mountain' -- normalise it to readable format
                    WHEN UPPER(TRIM(prd_line)) = 'R' THEN 'Road'
                    WHEN UPPER(TRIM(prd_line)) = 'S' THEN 'Other Sales'
                    WHEN UPPER(TRIM(prd_line)) = 'T' THEN 'Touring'
                    Else 'n/a'
               END AS prd_line
              ,CAST(prd_start_dt AS DATE) AS prd_start_dt
              ,CAST(
                LEAD(prd_start_dt) OVER (PARTITION BY prd_key ORDER BY prd_start_dt)-1 AS DATE  --Lead is used to return a value from the next row based on a specified order, allowing you to look ahead without using a self join.
                )AS prd_end_dt
        FROM bronze.crm_prd_info;
        SET @end_time = GETDATE();
        PRINT '>> Load Duration: ' + CAST(DATEDIFF(SECOND, @start_time, @end_time) AS NVARCHAR) + ' seconds';
        PRINT '>> -------------';

/* ==============================================================================================================================================================
Sales_details
--Data review revealed the ff; 
1) Some sales order date have 0 and some have count of less or more than 8. 20110105 counts 8. Action;Convert it to Null. Also convert the column to a date type
2) Some sls_sales are null or <= 0. Action; Recalculate sales as qty*price
3) Some sls_price are null or <= 0. Action; Recalculate price as sales/ qty, when price is<0,make it absolute.
4) sls_quantity is currently clean, but if it ever shows up as 0 when doing a division then convert to NULL to error bcz in mathematics, division by zero is undefined
=========================================================================================================================================================================*/
        SET @start_time = GETDATE();
        PRINT '>> Truncating Table: silver.crm_sales_details';
        TRUNCATE TABLE silver.crm_sales_details;
        PRINT '>> Inserting Data Into: silver.crm_sales_details';
        INSERT INTO silver.crm_sales_details (
            sls_ord_num,
            sls_prd_key,
            sls_cust_id,
            sls_order_dt,
            sls_ship_dt,
            sls_due_dt,
            sls_sales ,
            sls_quantity,
            sls_price )

          SELECT sls_ord_num,
              sls_prd_key,
              sls_cust_id,
              CASE WHEN sls_order_dt = 0 OR LEN(sls_order_dt) <> 8 THEN NULL
               ELSE CAST(CAST(sls_order_dt AS VARCHAR)AS DATE)
               END AS sls_order_dt,
    
              CASE WHEN sls_ship_dt = 0 OR LEN (sls_ship_dt) <> 8 THEN NULL
                   ELSE CAST(CAST(sls_ship_dt AS VARCHAR)AS DATE) -- An integer can not be converted directly to Date type, convert to Varchar first
               END AS sls_ship_dt,

              CASE WHEN sls_due_dt = 0 OR LEN (sls_due_dt) <> 8 THEN NULL
                   ELSE CAST(CAST(sls_due_dt AS VARCHAR)AS DATE)
               END AS sls_due_dt,

              CASE WHEN sls_sales IS NULL OR sls_sales <=0 OR sls_sales <> sls_quantity * ABS(sls_price) THEN sls_quantity * ABS(sls_price)
                   ELSE sls_sales
               END AS sls_sales,

              sls_quantity,

              CASE WHEN sls_price <0 THEN ABS(sls_price)
                   WHEN sls_price IS NULL OR sls_price =0 THEN ABS(sls_sales)/ NULLIF(sls_quantity,0) --convert to NULL to error bcz in mathematics, division by zero is undefined
                   ELSE sls_price
               END AS sls_price
        FROM bronze.crm_sales_details;
        SET @end_time = GETDATE();
        PRINT '>> Load Duration: ' + CAST(DATEDIFF(SECOND, @start_time, @end_time) AS NVARCHAR) + ' seconds';
        PRINT '>> -------------';

        PRINT '------------------------------------------------';
        PRINT 'Loading ERP Tables';
        PRINT '------------------------------------------------';

   /*===================================================================================================================================================================
   cust_az12 
   1) Some rows in the cid column contains NAS, while most dont; also the foreign key element in the cust info does not contain NAS.
   2) Some bdate are in the future
   3) gender column contains Abbrevations and empty cells
   Actions;  1) Remove all NAS prefix existing before cid, 2) Change all future dates to NULL 3) Change all abb gender to full words, and empty cells to NULL.
   =========================================================================================================================================================================*/

        SET @start_time = GETDATE();
        PRINT '>> Truncating Table: silver.erp_cust_az12';
        TRUNCATE TABLE silver.erp_cust_az12;
        PRINT '>> Inserting Data Into: silver.erp_cust_az12';
        INSERT INTO silver.erp_cust_az12 (
                         cid,
                         bdate,
                         gen)
        SELECT 
           CASE WHEN cid LIKE 'NAS%' THEN SUBSTRING(cid,4,LEN(cid))  --remove all instances of NAS where present
                ELSE cid
           END AS cid,
           CASE WHEN bdate > GETDATE() THEN NULL --Birthdays later than existing date is impossible. Dirty data cleaned out.
                ELSE bdate
           END AS bdate,
           CASE WHEN UPPER(TRIM(gen)) IN ('M', 'MALE') THEN 'Male'
                WHEN UPPER(TRIM(gen)) IN ('F', 'FEMALE') THEN 'Female' 
                ELSE 'n/a'
           END AS gen    -- Normalised gender column and handle missing values
        FROM bronze.erp_cust_az12;
        SET @end_time = GETDATE();
        PRINT '>> Load Duration: ' + CAST(DATEDIFF(SECOND, @start_time, @end_time) AS NVARCHAR) + ' seconds';
        PRINT '>> -------------';

  /* ==============================================================================================================================================================
  erp_loc_a101 
  -- 1) cid column does not match the cid column in silver.crm_cust_info. cid key here is hyphenated when it should not be
  -- 2) cntry column has abbreviations and incomplete info.
  ================================================================================================================================================================*/
        SET @start_time = GETDATE();
        PRINT '>> Truncating Table: silver.erp_loc_a101';
        TRUNCATE TABLE silver.erp_loc_a101;
        PRINT '>> Inserting Data Into: silver.erp_loc_a101';
        INSERT INTO silver.erp_loc_a101(
                cid,
                cntry)
        SELECT 
            REPLACE(cid,'-','') AS cid,
            CASE WHEN TRIM(cntry) = 'DE' THEN 'Germany'
                 WHEN TRIM(cntry) IN ('US', 'USA') THEN 'United States'
                 WHEN TRIM(cntry) = '' OR cntry IS NULL THEN 'n/a'
                 ELSE TRIM(cntry)
        END AS cntry
        FROM bronze.erp_loc_a101;
        SET @end_time = GETDATE();
        PRINT '>> Load Duration: ' + CAST(DATEDIFF(SECOND, @start_time, @end_time) AS NVARCHAR) + ' seconds';
        PRINT '>> -------------';

/* =====================================================================================================================================================
erp_px_cat_glv2
--- Review shows no issues
==========================================================================================================================================================*/

        SET @start_time = GETDATE();
        PRINT '>> Truncating Table: silver.erp_px_cat_g1v2';
        TRUNCATE TABLE silver.erp_px_cat_g1v2;
        PRINT '>> Inserting Data Into: silver.erp_px_cat_g1v2';
        INSERT INTO silver.erp_px_cat_g1v2(
              id,
              cat,
              subcat,
              maintenance)

        SELECT
          id,
          cat,
          subcat,
          maintenance
        FROM bronze.erp_px_cat_g1v2;
        SET @end_time = GETDATE();
        PRINT '>> Load Duration: ' + CAST(DATEDIFF(SECOND, @start_time, @end_time) AS NVARCHAR) + ' seconds';
        PRINT '>> -------------';

        SET @batch_end_time = GETDATE();
        PRINT '=========================================='
        PRINT 'Loading Silver Layer is Completed';
        PRINT '   - Total Load Duration: ' + CAST(DATEDIFF(SECOND, @batch_start_time, @batch_end_time) AS NVARCHAR) + ' seconds';
        PRINT '=========================================='

    END TRY
    BEGIN CATCH
        PRINT '==========================================';
        PRINT 'ERROR OCCURRED DURING LOADING SILVER LAYER';
        PRINT 'Error Message: ' + ERROR_MESSAGE();
        PRINT 'Error Number: ' + CAST (ERROR_NUMBER() AS NVARCHAR);
        PRINT 'Error State: ' + CAST (ERROR_STATE() AS NVARCHAR);
        PRINT '==========================================';  
        THROW;
    END CATCH 
END
